import Foundation

/// What a group's page (`GroupInfoView`) shows, picked from what its relay
/// sent. Pure, so `MediaLogicTests` compiles it. Android twin: none yet.
///
/// - A private group you're not in is its public details only (`isLocked`).
/// - Activity, photos and links come from messages the chat would show as
///   they are (`GroupWebFold`): someone outside your web waits behind
///   Reveal, and someone blocked or muted isn't on the page at all.
enum GroupPage {
    static let activityRows = 3
    static let mediaCells = 6
    static let linkRows = 3
    static let followRows = 3

    // MARK: - What you may see

    /// Only the public details: a private group you haven't joined.
    static func isLocked(isMember: Bool, isPrivate: Bool) -> Bool { !isMember && isPrivate }

    /// Whether the page itself reads the chat: a group you haven't joined,
    /// once its details say it isn't private. (One you're in is read already.)
    static func readsChat(isMember: Bool, isPrivate: Bool?, open: Bool) -> Bool {
        open && !isMember && isPrivate == false
    }

    // MARK: - Messages

    /// A message taken apart once: its photos, videos and web links.
    struct Parts: Equatable {
        var images: [URL] = []
        var videos: [URL] = []
        var links: [URL] = []
    }

    /// `types` is what each link is (imeta, then the probe). A locked file is
    /// neither a photo nor a link here, and a bare blob link nobody has named
    /// yet isn't listed as a web page.
    static func parts(_ m: GroupMessage, types: [String: String]) -> Parts {
        let split = DMAttachment.namingFiles(DMAttachment.split(m.content, withVideos: true, types: types))
        let blobs = Set(ChatMediaTypes.unknownBlobLinks(in: split.text, known: types))
        var links: [URL] = []
        for url in ProfileBioLinks.links(in: MessageLinks.split(split.text).text).map(\.url)
        where !blobs.contains(url) && !links.contains(url) { links.append(url) }
        return Parts(images: split.images, videos: split.videos, links: links)
    }

    struct Activity: Equatable {
        /// The newest messages that show, newest first.
        var rows: [GroupMessage]
        /// Newer ones from outside your web, newest first: one Reveal row.
        var held: [GroupMessage]
    }

    /// `messages` oldest first, as the timeline keeps them.
    static func activity(_ messages: [GroupMessage], limit: Int = activityRows,
                         fold: (GroupMessage) -> GroupWebFold.Fold) -> Activity {
        var out = Activity(rows: [], held: [])
        for m in messages.reversed() {
            switch fold(m) {
            case .shown: out.rows.append(m)
            case .outside: out.held.append(m)
            case .blocked: break
            }
            if out.rows.count == limit { break }
        }
        return out
    }

    /// "Photo and message from outside your web", or "4 messages from outside your web".
    static func heldLabel(_ held: [GroupMessage], parts: (GroupMessage) -> Parts) -> String {
        guard held.count == 1, let m = held.first else { return "\(held.count) messages from outside your web" }
        let split = DMAttachment.split(m.content, withVideos: true, types: m.mediaTypes)
        let p = parts(m)
        return GroupWebFold.label(.outside, hasText: !split.text.isEmpty, photos: p.images.count, videos: p.videos.count)
    }

    struct Media: Identifiable, Equatable {
        let url: URL
        let isVideo: Bool
        let sender: String
        var id: URL { url }
    }

    /// Every photo and video in `shown` (oldest first), newest first, each once.
    static func media(_ shown: [GroupMessage], parts: (GroupMessage) -> Parts) -> [Media] {
        var seen = Set<URL>()
        return shown.reversed().flatMap { m -> [Media] in
            let p = parts(m)
            return p.images.map { Media(url: $0, isVideo: false, sender: m.senderPubkey) }
                + p.videos.map { Media(url: $0, isVideo: true, sender: m.senderPubkey) }
        }
        .filter { seen.insert($0.url).inserted }
    }

    struct Link: Identifiable, Equatable {
        let url: URL
        let sender: String
        let createdAt: Int
        var id: URL { url }
    }

    /// The newest web links in `shown`, each once (its newest post).
    static func links(_ shown: [GroupMessage], limit: Int = linkRows, parts: (GroupMessage) -> Parts) -> [Link] {
        var seen = Set<URL>()
        var out: [Link] = []
        for m in shown.reversed() {
            for url in parts(m).links where seen.insert(url).inserted {
                out.append(Link(url: url, sender: m.senderPubkey, createdAt: m.createdAt))
                if out.count == limit { return out }
            }
        }
        return out
    }

    /// A link as its row writes it: no scheme, no `www.`, no closing slash.
    static func shortLink(_ url: URL) -> String {
        var text = url.absoluteString
        if let range = text.range(of: "://") { text = String(text[range.upperBound...]) }
        if text.hasPrefix("www.") { text.removeFirst(4) }
        if text.hasSuffix("/") { text.removeLast() }
        return text
    }

    // MARK: - People

    struct People: Equatable {
        var admins: [GroupMember]
        /// Members you follow, in your follow list's order.
        var follows: [GroupMember]
        var others: [GroupMember]
        var count: Int { admins.count + follows.count + others.count }
    }

    /// Admins first, then who you follow, then everyone else; each person once.
    static func people(admins: [GroupMember]?, members: [GroupMember]?, follows: [String]) -> People {
        let admins = admins ?? []
        let adminKeys = Set(admins.map(\.pubkey))
        let rest = (members ?? []).filter { !adminKeys.contains($0.pubkey) }
        let byKey = Dictionary(rest.map { ($0.pubkey, $0) }, uniquingKeysWith: { first, _ in first })
        var taken = Set<String>()
        let followed = follows.compactMap { key in taken.insert(key).inserted ? byKey[key] : nil }
        let followedKeys = Set(followed.map(\.pubkey))
        return People(admins: admins, follows: followed, others: rest.filter { !followedKeys.contains($0.pubkey) })
    }

    /// "Ann, who you follow, is in it", "Ann, Bo and 3 more you follow are in it".
    static func followsLine(_ names: [String], total: Int) -> String {
        switch (names.count, total) {
        case (1, 1): return "\(names[0]), who you follow, is in it"
        case (2, 2): return "\(names[0]) and \(names[1]), who you follow, are in it"
        case (2, let n) where n > 2:
            return "\(names[0]), \(names[1]) and \(n - 2) more you follow are in it"
        default: return "\(total) people you follow are in it"
        }
    }
}
