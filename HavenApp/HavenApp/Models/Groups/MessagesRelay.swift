import Foundation

/// What the Messages screen shows of your groups: each relay you have a chat
/// on, and its chats, newest activity first. Worked out by `MessagesRelays`
/// when something changes, never while drawing, and saved, so a launch shows
/// the last order, names and counts before any relay answers. No message text
/// is kept. Pure, so `MediaLogicTests` compiles it.
struct MessagesChat: Identifiable, Codable, Equatable {
    let ref: GroupRef
    var name: String
    var picture: String?
    /// created_at of its newest message; 0 while it has none.
    var lastAt = 0
    var lastID: String?
    /// Messages from others since it was last open here.
    var unread = 0
    /// Muted, or Mentions only: its count is grey and its relay leaves it out.
    var quiet = false
    var voice = 0
    /// Its history came in since launch.
    var loaded = false
    /// Why it can't be shown right now.
    var problem: String?

    var id: String { ref.canonicalId }
    /// How the iPad's two panes and a search hit name it, apart from a person's key.
    static func tag(_ ref: GroupRef) -> String { "group:" + ref.canonicalId }
    var pictureURL: URL? { MessagesRelay.https(picture) }

    enum CodingKeys: String, CodingKey { case ref, name, picture, lastAt, unread, quiet }

    init(ref: GroupRef, name: String) {
        self.ref = ref
        self.name = name
    }

    /// `old` is what was shown before (this launch or the last one) and stands
    /// in until the history is in, so the order and the counts don't jump.
    /// `seen` is the read mark: a chat opened since `old` was saved is read.
    mutating func fill(messages: [GroupMessage], loaded: Bool, seen: Int?, old: MessagesChat?) {
        self.loaded = loaded
        lastAt = messages.last?.createdAt ?? 0
        lastID = messages.last?.id
        unread = GroupUnreadRule.newCount(messages, seen: seen)
        guard !loaded, let old else { return }
        if old.lastAt > (seen ?? 0) { unread = max(unread, old.unread) }
        lastAt = max(lastAt, old.lastAt)
    }

    static func isBefore(_ a: MessagesChat, _ b: MessagesChat) -> Bool {
        if a.lastAt != b.lastAt { return a.lastAt > b.lastAt }
        let order = a.name.localizedCaseInsensitiveCompare(b.name)
        return order == .orderedSame ? a.id < b.id : order == .orderedAscending
    }
}

/// One relay in the row on top of Messages.
struct MessagesRelay: Identifiable, Codable, Equatable {
    let url: String
    var name: String
    var icon: String?
    /// Your chats there, newest activity first.
    var chats: [MessagesChat]
    /// Chats there you asked to join, waiting for an admin.
    var requested: [GroupRef] = []

    var id: String { url }
    var iconURL: URL? { Self.https(icon) }
    var unread: Int { chats.reduce(0) { $0 + ($1.quiet ? 0 : $1.unread) } }
    var inVoice: Int { chats.reduce(0) { $0 + $1.voice } }
    var lastAt: Int { chats.first?.lastAt ?? 0 }

    /// The relays of `chats`, and those with only a request waiting.
    static func list(_ chats: [MessagesChat], requested: [GroupRef] = [],
                     name: (String) -> String, icon: (String) -> String?) -> [MessagesRelay] {
        var byRelay = Dictionary(grouping: chats, by: \.ref.relayURL)
        let asked = Dictionary(grouping: requested, by: \.relayURL)
        for url in asked.keys where byRelay[url] == nil { byRelay[url] = [] }
        return byRelay.map { url, chats in
            MessagesRelay(url: url, name: name(url), icon: icon(url), chats: chats.sorted(by: MessagesChat.isBefore),
                          requested: asked[url] ?? [])
        }
        .sorted(by: isBefore)
    }

    /// Newest activity first, then by name; the address settles a tie, so
    /// the order never jumps between two draws.
    static func isBefore(_ a: MessagesRelay, _ b: MessagesRelay) -> Bool {
        if a.lastAt != b.lastAt { return a.lastAt > b.lastAt }
        let order = a.name.localizedCaseInsensitiveCompare(b.name)
        return order == .orderedSame ? a.url < b.url : order == .orderedAscending
    }

    static func badge(_ count: Int) -> String { count > 99 ? "99+" : "\(count)" }

    /// "3 chats, 7 new, 6 in voice", after the relay's name.
    var spoken: String {
        var parts = [chats.count == 1 ? "1 chat" : "\(chats.count) chats"]
        if unread > 0 { parts.append("\(unread) new") }
        if inVoice > 0 { parts.append("\(inVoice) in voice") }
        return parts.joined(separator: ", ")
    }

    static func https(_ text: String?) -> URL? {
        guard let text, let url = URL(string: text), url.scheme?.lowercased() == "https" else { return nil }
        return url
    }
}
