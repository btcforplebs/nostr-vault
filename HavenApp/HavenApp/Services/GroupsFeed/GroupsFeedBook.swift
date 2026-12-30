import CryptoKit
import Foundation

/// One relay's posts for the Groups feed: checked, filtered and sorted here,
/// off the main thread, so the screen only ever takes a finished list.
/// Used on `GroupsFeedModel`'s queue only.
final class GroupsFeedBook: @unchecked Sendable {
    /// A finished list for the screen.
    struct Shown {
        var notes: [FeedNote] = []
        var media: [FeedNote] = []
        /// Posts on hand that your Web of Trust leaves out.
        var hidden = 0
        /// The relay has these at all, whoever posted them.
        var hasNotes = false
        var hasMedia = false
    }

    /// Who may show and who may not, taken on the main thread.
    struct Gate {
        /// nil is everyone.
        var trust: Set<String>?
        var blocked: Set<String> = []
        var mutes = MuteList()
    }

    let address: String
    private var file: URL?
    /// Newest first.
    private var posts: [FeedNote] = []
    private var raw: [String: String] = [:]
    private var seen = Set<String>()
    private var gate: Gate
    private var pageIDs = Set<String>()
    private var overlapped = false

    init(address: String, account: String, gate: Gate) {
        self.address = address
        self.gate = gate
        file = Self.file(address: address, account: account)
    }

    var oldest: Int? { posts.last.map { Int(FeedEventTime.seconds($0.createdAt)) } }
    var isEmpty: Bool { posts.isEmpty }
    var count: Int { posts.count }

    func set(_ gate: Gate) { self.gate = gate }

    /// Before the newest page is asked for.
    func beginPage() {
        pageIDs = []
        overlapped = false
    }

    /// Takes one event in. The post and its JSON when it is new and usable.
    @discardableResult
    func add(_ event: [String: Any], page: Bool = false) -> (FeedNote, String)? {
        guard let id = event["id"] as? String else { return nil }
        if page { pageIDs.insert(id) }
        guard !seen.contains(id) else {
            if page { overlapped = true }
            return nil
        }
        guard let tags = event["tags"] as? [[String]], !GroupsFeedRules.isGroupContent(tags),
              let (note, json) = RelaysFeedModel.note(from: event, blocked: gate.blocked, mutes: gate.mutes,
                                                      kinds: GroupsFeedRules.kinds) else { return nil }
        // A repost can carry a group's message too.
        guard !GroupsFeedRules.isGroupContent(note.tags) else { return nil }
        insert(note, json: json)
        return (note, json)
    }

    func insert(_ note: FeedNote, json: String?) {
        guard seen.insert(note.id).inserted else { return }
        raw[note.id] = json
        var low = 0, high = posts.count
        while low < high {
            let mid = (low + high) / 2
            if posts[mid].createdAt >= note.createdAt { low = mid + 1 } else { high = mid }
        }
        posts.insert(note, at: low)
        if posts.count > GroupsFeedRules.maxPosts { raw[posts.removeLast().id] = nil }
    }

    /// The newest page is in: saved posts too far behind it go.
    func endPage() {
        guard GroupsFeedRules.leavesHole(received: pageIDs.count, overlapped: overlapped) else { return }
        for post in posts where !pageIDs.contains(post.id) { raw[post.id] = nil }
        posts.removeAll { !pageIDs.contains($0.id) }
    }

    func shown() -> Shown {
        var out = Shown()
        for post in posts {
            if gate.blocked.contains(post.pubkey) || post.repostedBy.map(gate.blocked.contains) == true { continue }
            let isVideo = GroupsFeedRules.videoKinds.contains(post.kind)
            let hasMedia = !post.mediaURLs.isEmpty
            if !isVideo { out.hasNotes = true }
            if hasMedia { out.hasMedia = true }
            // A repost shows when the person who reposted it is trusted.
            if let trust = gate.trust, !trust.contains(post.repostedBy ?? post.pubkey) {
                out.hidden += 1
                continue
            }
            if !isVideo { out.notes.append(post) }
            if hasMedia { out.media.append(post) }
        }
        return out
    }

    // MARK: - Saved posts

    /// `groupsfeed-<account>-<address>.json`: Delete Account removes the files that
    /// carry the account's key in their name, Factory Reset the whole folder.
    private static func file(address: String, account: String) -> URL? {
        guard !account.isEmpty,
              let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let short = SHA256.hash(data: Data(address.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent("Haven/groupsfeed-\(account)-\(short).json")
    }

    /// The posts kept from last time. Checked again like any other.
    func load() -> [(FeedNote, String)] {
        guard posts.isEmpty, let file, let data = try? Data(contentsOf: file),
              let events = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return events.compactMap { add($0) }
    }

    func save() {
        guard let file else { return }
        let lines = posts.lazy.compactMap { self.raw[$0.id] }.prefix(GroupsFeedRules.saved)
        guard !lines.isEmpty else { try? FileManager.default.removeItem(at: file); return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data("[\(lines.joined(separator: ","))]".utf8).write(to: file, options: .atomic)
    }

    /// Factory Reset or Delete Account: nothing is written again.
    func forget() { file = nil }
}
