import Foundation

/// Which conversation a NIP-17 message belongs to. NIP-17: "the set of
/// pubkey + p tags defines a chat room". A message sent to you and two others
/// used to land in the sender's one-to-one thread, so a reply there went to
/// the sender only and the others were silently dropped (groups plan §4).
///
/// A conversation's id is everyone in it except you. With one other person it
/// is still their hex pubkey, so every one-to-one thread keeps its id. With
/// more, it is `room:` and their sorted pubkeys joined by commas.
/// Android twin: data/model/dm/DMRoom.kt.
enum DMRoom {
    static let prefix = "room:"

    /// Everyone in the conversation except `me`: the sender and every `p`,
    /// lowercased, sorted, once each. A malformed pubkey is skipped. A note to
    /// yourself (nobody else in it) is `[me]`.
    static func others(sender: String, pTags: [String], me: String) -> [String] {
        let own = me.lowercased()
        let everyone = Set(([sender] + pTags).map { $0.lowercased() }.filter(isHexPubkey))
        let others = everyone.subtracting([own]).sorted()
        return others.isEmpty ? [own] : others
    }

    /// The conversation id for these people (from `others`).
    static func id(_ others: [String]) -> String {
        others.count == 1 ? others[0] : prefix + others.joined(separator: ",")
    }

    /// The conversation id for a message from `sender` naming `pTags`.
    static func id(sender: String, pTags: [String], me: String) -> String {
        id(others(sender: sender, pTags: pTags, me: me))
    }

    /// Most other people a chat is sent to, one copy each (a message, a
    /// reaction or taking one back). More is no chat any client sends to one
    /// by one, and each copy may be a signer request.
    static let maxMembers = 25

    /// The members of `id` a send goes to, one wrap each: nil when they
    /// can't be read (a bad key, yourself among them, nobody) or there are
    /// more than `maxMembers`.
    static func sendMembers(_ id: String, me: String) -> [String]? {
        let list = Self.members(id)
        guard !list.isEmpty, list.count <= maxMembers, list.allSatisfy(isHexPubkey),
              !list.contains(me) else { return nil }
        return list
    }

    /// Whether `id` is a conversation with more than one other person.
    static func isRoom(_ id: String) -> Bool { id.hasPrefix(prefix) }

    /// The other people in conversation `id`: the one pubkey of a one-to-one
    /// thread, or every member of a room.
    static func members(_ id: String) -> [String] {
        guard isRoom(id) else { return [id] }
        return id.dropFirst(prefix.count).split(separator: ",").map(String.init)
    }

    /// The conversation is hidden only when everyone else in it is blocked;
    /// in a room, a blocked member's own messages are hidden instead.
    static func isBlocked(_ id: String, in blocked: Set<String>) -> Bool {
        members(id).allSatisfy { BlockedPeople.isBlocked($0, in: blocked) }
    }

    /// Inbox rather than Requests when any member is someone you trust.
    static func anyMember(of id: String, in set: Set<String>) -> Bool {
        members(id).contains { set.contains($0.lowercased()) || set.contains($0) }
    }

    static func isHexPubkey(_ s: String) -> Bool {
        s.count == 64 && s.allSatisfy { $0.isHexDigit }
    }
}
