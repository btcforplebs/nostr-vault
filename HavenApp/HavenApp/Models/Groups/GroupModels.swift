import Foundation

/// NIP-29 group values shown by the Messages tab (groups rebuild A1,
/// RESEARCH/NV_GROUPS_REBUILD_PLAN_2026_12_03.md). Restored from the October
/// `GroupModels.swift` (f20bc9d6f^) and trimmed: no whole-conversation
/// `Codable` cache, and members and admins are read the NIP-29 way (roles
/// are every entry after the pubkey). Pure, so `MediaLogicTests` compiles it.
/// Android twin: data/model/groups/GroupModels.kt.

/// Name, picture, banner and about from a kind 39000.
struct GroupInfo: Equatable {
    let ref: GroupRef
    var name: String
    var picture: String
    var about: String
    /// The wide picture over the group's page; most groups have none.
    var banner: String
    var isPrivate: Bool
    var isClosed: Bool

    var pictureURL: URL? { Self.https(picture) }
    var bannerURL: URL? { Self.https(banner) }

    private static func https(_ text: String) -> URL? {
        guard let url = URL(string: text), url.scheme?.lowercased() == "https" else { return nil }
        return url
    }

    /// Longest group name kept, in characters.
    static let maxNameLength = 100

    /// A group name as the app keeps it: control characters (newlines, tabs,
    /// bidi overrides…) dropped, trimmed, and at most `maxNameLength`
    /// characters. The name comes from the relay and goes back out in the
    /// account's 10009, so it is bounded here once.
    static func cleanName(_ raw: String) -> String {
        let kept = String(String.UnicodeScalarView(raw.unicodeScalars.filter {
            $0.properties.generalCategory != .control && !(0x202A...0x202E).contains($0.value)
                && !(0x2066...0x2069).contains($0.value)
        }))
        let trimmed = kept.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.prefix(maxNameLength)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The 39000's fields. A 39000 for another group (its `d` differs) is nil.
    init?(event: GroupWireEvent, ref: GroupRef) {
        guard event.kind == GroupKinds.metadata, event.firstTagValue("d") == ref.groupId else { return nil }
        self.ref = ref
        let name = Self.cleanName(event.firstTagValue("name") ?? "")
        self.name = name.isEmpty ? ref.groupId : name
        picture = event.firstTagValue("picture") ?? ""
        about = event.firstTagValue("about") ?? ""
        banner = event.firstTagValue("banner") ?? ""
        isPrivate = event.tags.contains { $0.first == "private" }
        isClosed = event.tags.contains { $0.first == "closed" }
    }
}

/// One person in a 39001 (admins, with roles) or 39002 (members).
struct GroupMember: Identifiable, Equatable {
    let pubkey: String
    var roles: [String]

    var id: String { pubkey }

    /// `["p", <pubkey>, <role>, <role>…]` from a 39001 or 39002. Tags that
    /// don't name a 64-hex pubkey are skipped; a pubkey listed twice is kept once.
    static func list(from event: GroupWireEvent, ref: GroupRef) -> [GroupMember]? {
        guard event.kind == GroupKinds.admins || event.kind == GroupKinds.members,
              event.firstTagValue("d") == ref.groupId else { return nil }
        var seen = Set<String>()
        var out: [GroupMember] = []
        for tag in event.tags where tag.count >= 2 && tag[0] == "p" {
            let pubkey = tag[1].lowercased()
            guard GroupWireEvent.isHex64(pubkey), seen.insert(pubkey).inserted else { continue }
            out.append(GroupMember(pubkey: pubkey, roles: Array(tag.dropFirst(2)).filter { !$0.isEmpty }))
        }
        return out
    }
}

/// A chat message (kind 9) in one group.
struct GroupMessage: Identifiable, Equatable {
    let id: String
    let senderPubkey: String
    let content: String
    let createdAt: Int
    let kind: Int
    let isFromMe: Bool
    /// What its links are, from its `imeta` tags (url → MIME), so a photo or
    /// video shows even when its link has no extension (ChatMediaTypes).
    let mediaTypes: [String: String]
    /// Each link's width / height, from its `imeta` `dim` (ChatMediaTypes.aspects).
    let mediaAspects: [String: Double]
    /// The message this one replies to (GroupReply: a `q`, or an `e` marked reply).
    let replyTo: String?
    /// The custom emoji its words use (`MessageEmoji.of`).
    let emoji: [CustomEmoji]?

    var timestamp: Date { Date(timeIntervalSince1970: TimeInterval(createdAt)) }

    /// A message of `ref`'s group: its `h` must be the group id. Kinds other
    /// than chat (9) are not shown in v1 (threads, 11/12, are out of scope).
    init?(event: GroupWireEvent, ref: GroupRef, me: String) {
        guard event.kind == GroupKinds.chat, event.firstTagValue("h") == ref.groupId else { return nil }
        id = event.id
        senderPubkey = event.pubkey
        content = event.content
        createdAt = event.createdAt
        kind = event.kind
        mediaTypes = ChatMediaTypes.imeta(event.tags)
        mediaAspects = ChatMediaTypes.aspects(event.tags)
        replyTo = GroupReply.parentId(event.tags)
        emoji = MessageEmoji.of(event.content, tags: event.tags)
        isFromMe = !me.isEmpty && event.pubkey == me.lowercased()
    }
}

/// The messages of one group, oldest first, each id once. Events can arrive
/// from the history REQ and live, twice, and out of order.
struct GroupTimeline: Equatable {
    private(set) var messages: [GroupMessage] = []
    private var ids = Set<String>()

    /// Adds `message`; false when it was already there.
    @discardableResult
    mutating func insert(_ message: GroupMessage) -> Bool {
        guard ids.insert(message.id).inserted else { return false }
        let index = messages.lastIndex { ($0.createdAt, $0.id) <= (message.createdAt, message.id) }
            .map { $0 + 1 } ?? 0
        messages.insert(message, at: index)
        return true
    }

    func contains(_ id: String) -> Bool { ids.contains(id) }

    /// Takes out messages an admin deleted (9005). The ids stay known, so a
    /// late echo of one doesn't bring it back.
    mutating func remove(_ removed: [String]) {
        let gone = Set(removed.map { $0.lowercased() })
        guard !gone.isEmpty else { return }
        messages.removeAll { gone.contains($0.id) }
        ids.formUnion(gone)
    }
}
