import Foundation

/// A post your vault kept trying to send for 7 days, that no relay ever took.
/// The vault stops trying then (haven-go blast_pending.go) and says so only in
/// its log; the app reads the line and tells you which post it was.
struct DroppedPost: Codable, Equatable, Identifiable {
    let id: String
    let account: String
    let createdAt: Int64
    let text: String

    var date: Date { Date(timeIntervalSince1970: TimeInterval(createdAt)) }
}

struct DroppedPosts: Codable, Equatable {
    /// Told, but not yet read from the vault's store: the line carries only
    /// the id. Kept on disk, so quitting in between loses nothing.
    private(set) var unread: [String: Date] = [:]
    /// Shown until the person has seen them. Oldest first.
    private(set) var posts: [DroppedPost] = []

    /// The vault's line; Android reads the same words.
    static let marker = "dropping a note that never reached a relay"

    /// How long an id the store has no post for is asked about again.
    static let unreadMaxAge: TimeInterval = 7 * 24 * 3600

    /// The post's id in the vault's line, nil for any other line.
    static func id(in line: String) -> String? {
        // Byte check first: this runs on every relay log line (RelayLogBytes).
        guard RelayLogBytes.contains(line, marker), let at = line.range(of: marker),
              let id = line[at.upperBound...].range(of: " id=") else { return nil }
        let hex = String(line[id.upperBound...].prefix { $0.isHexDigit })
        return hex.count == 64 ? hex.lowercased() : nil
    }

    /// The kinds a person would call a post: they hold words or media of
    /// yours. Likes, reposts, follow lists and settings travel the same way,
    /// and there is nothing to read back in those.
    static func isPost(kind: Int) -> Bool {
        [1, 20, 21, 22, 1111, 1222, 1244, 30023, 30402, 34235, 34236].contains(kind)
    }

    mutating func heard(_ ids: [String], now: Date) {
        for id in ids where unread[id] == nil && !posts.contains(where: { $0.id == id }) { unread[id] = now }
    }

    /// What the store answered for the unread ids. One it has no answer for is
    /// asked again next time, for a week.
    mutating func read(_ events: [NostrEvent], now: Date) {
        for event in events where unread.removeValue(forKey: event.id) != nil && Self.isPost(kind: event.kind) {
            posts.append(DroppedPost(id: event.id, account: event.pubkey.lowercased(),
                                     createdAt: event.created_at, text: Self.text(of: event)))
        }
        posts.sort { $0.createdAt < $1.createdAt }
        unread = unread.filter { now.timeIntervalSince($0.value) < Self.unreadMaxAge }
    }

    /// Seen: these need not be shown again.
    mutating func seen(_ ids: [String]) {
        posts.removeAll { ids.contains($0.id) }
    }

    func posts(of account: String) -> [DroppedPost] {
        posts.filter { $0.account == account.lowercased() }
    }

    /// The feed's line; nil with nothing to tell.
    static func line(_ posts: [DroppedPost]) -> String? {
        guard !posts.isEmpty else { return nil }
        return posts.count == 1 ? "1 post was never sent" : "\(posts.count) posts were never sent"
    }

    /// The title of an article or listing, else the post's own words.
    static func text(of event: NostrEvent) -> String {
        let title = event.tags.first { $0.count > 1 && $0[0] == "title" }?[1] ?? ""
        for words in [title, event.content] {
            let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
            if !words.isEmpty { return words }
        }
        return "A photo or video"
    }
}
