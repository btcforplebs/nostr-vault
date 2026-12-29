import Foundation

/// What the screens show about a group that isn't a message (A3).
extension GroupService {
    /// The 39000 name, else the name the 10009 gave it, else its id.
    static func displayName(_ entry: GroupList10009.Entry, state: GroupState?) -> String {
        if let name = state?.info?.name, name != entry.ref.groupId { return name }
        return entry.name ?? entry.ref.groupId
    }

    func displayName(_ ref: GroupRef) -> String {
        let entry = entries.first { $0.ref == ref } ?? GroupList10009.Entry(ref: ref, name: nil)
        return Self.displayName(entry, state: states[ref])
    }

    /// Why the group can't be shown right now: its relay can't be reached,
    /// or the relay refused the REQ (its reason). nil when all is well.
    func problem(for ref: GroupRef) -> String? {
        if let problem = states[ref]?.problem { return problem }
        if relayStates[ref.relayURL] == .error { return "Can't reach \(ref.host)" }
        return nil
    }

    /// What to call a group member: "You", their profile name, or the start
    /// of their key until the profile loads (the same everywhere in groups).
    func memberName(_ pubkey: String, profiles: [String: FeedProfile]) -> String {
        if pubkey == account { return "You" }
        return profiles[pubkey]?.bestName ?? String(pubkey.prefix(8)) + "…"
    }

    /// The group's messages and ours still on the way, oldest first.
    func chatItems(_ ref: GroupRef) -> [GroupChatItem] {
        let sent = (states[ref]?.timeline.messages ?? []).map { GroupChatItem.message($0) }
        let mine = outgoing.values.filter { $0.ref == ref }.map { GroupChatItem.outgoing($0) }
        // The timeline is in order already.
        guard !mine.isEmpty else { return sent }
        return (sent + mine).sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    }
}

/// One bubble in a group chat.
enum GroupChatItem: Identifiable, Equatable {
    case message(GroupMessage)
    case outgoing(GroupService.Outgoing)

    var id: String {
        switch self {
        case .message(let m): return m.id
        case .outgoing(let o): return o.id
        }
    }

    /// Ours still on its way, or not sent.
    var outgoingID: String? {
        if case .outgoing(let o) = self { return o.id }
        return nil
    }

    var isFromMe: Bool {
        switch self {
        case .message(let m): return m.isFromMe
        case .outgoing: return true
        }
    }

    var createdAt: Int {
        switch self {
        case .message(let m): return m.createdAt
        case .outgoing(let o): return o.createdAt
        }
    }
}
