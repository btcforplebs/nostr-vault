import Foundation

/// The events a NIP-29 group's creator and admins send (create and admin
/// tools, Logen 2026-12-03 "do it all in vault"): create (9007), edit
/// metadata (9002), remove a member (9001), delete a message (9005), make
/// an invite code (9009) and delete the group (9008). Pure tag builders, so
/// they are unit-tested (MediaLogicTests GroupAdminTests).
///
/// relay29/pyramid apply a 9002 as a whole replacement (nip29
/// moderation_actions.go EditMetadata): what it leaves out is cleared. So
/// every edit here carries every field of the group's current relay-signed
/// 39000, changing only what the admin changed (the `GroupVoiceEdit` rule).
/// Android twin: data/model/groups/GroupAdmin.kt.
enum GroupAdmin {
    static let editMetadataKind = 9002
    static let deleteEventKind = 9005
    static let createGroupKind = 9007
    static let deleteGroupKind = 9008
    static let createInviteKind = 9009

    /// Where a new group goes unless the creator picks another relay.
    static let defaultRelay = "wss://gang.nostrvault.app"

    /// The fields a creator or admin sets.
    struct Details: Equatable {
        var name: String
        var about: String
        var picture: String
        /// Closed: the relay doesn't let people in by themselves (an
        /// admin adds them, or an invite code where the relay checks codes).
        var closed: Bool
    }

    /// Tags of a 39000 that are about the event, not the group, or that the
    /// edit sets itself: never copied from the current 39000.
    private static let replaced: Set<String> = ["d", "h", "-", "name", "about", "picture", "open", "closed"]

    /// A fresh group id: 12 of `a-z0-9`, so it never needs escaping (NIP-29
    /// leaves the id to the creator; relay29 takes the `h` as given).
    static func newGroupId() -> String {
        let chars = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        var rng = SystemRandomNumberGenerator()
        return String((0..<12).map { _ in chars.randomElement(using: &rng)! })
    }

    /// An invite code: 10 of `a-z2-9` without look-alikes (0/o, 1/l/i), easy to read aloud.
    static func newInviteCode() -> String {
        let chars = Array("abcdefghjkmnpqrstuvwxyz23456789")
        var rng = SystemRandomNumberGenerator()
        return String((0..<10).map { _ in chars.randomElement(using: &rng)! })
    }

    static func createTags(_ ref: GroupRef) -> [[String]] { [["h", ref.groupId]] }

    /// The NIP-29 moderation kinds (9000-9009) this app signs.
    static func isModerationKind(_ kind: Int) -> Bool { (9000...9009).contains(kind) }

    // Pyramid and relay29 stamp the 39000 with the change's created_at and
    // keep the first on a tie, so a create's 9002 sent in the 9007's second
    // left the group with no name: one admin event per group per second.
    /// The second the next admin event of a group goes out in: now, or the
    /// one after the last taken, whichever is later. Taken before waiting,
    /// so calls that wait at the same time get different seconds.
    static func nextAdminSecond(now: TimeInterval, lastAdminSecond: Int?) -> Int {
        max(Int(now), (lastAdminSecond ?? Int.min / 2) + 1)
    }

    /// Whether a 39000 stamped `createdAt` may replace the one shown.
    static func isNewerMetadata(_ createdAt: Int, than shown: Int) -> Bool { createdAt >= shown }

    /// The 9002 for `details`, on top of the group's current 39000 tags
    /// (nil right after a create, when there is none yet). Keeps every
    /// other field (`private`/`public`, `livekit`, `supported_kinds`…).
    /// nil when `current` is another group's 39000.
    static func editTags(_ ref: GroupRef, details: Details, current: [[String]]?) -> [[String]]? {
        if let current, current.first(where: { $0.first == "d" })?.dropFirst().first != ref.groupId { return nil }
        var out: [[String]] = [["h", ref.groupId],
                               ["name", details.name.trimmingCharacters(in: .whitespacesAndNewlines)],
                               ["about", details.about.trimmingCharacters(in: .whitespacesAndNewlines)],
                               ["picture", details.picture.trimmingCharacters(in: .whitespacesAndNewlines)],
                               [details.closed ? "closed" : "open"]]
        let kept = (current ?? []).filter { tag in tag.first.map { !replaced.contains($0) } ?? false }
        out.append(contentsOf: kept)
        // A brand-new group says it is public, so the relay doesn't guess.
        if !out.contains(where: { $0.first == "public" || $0.first == "private" }) { out.append(["public"]) }
        return out
    }

    /// The group's current fields as the edit screen starts them.
    static func details(from info: GroupInfo?, ref: GroupRef) -> Details {
        guard let info else { return Details(name: "", about: "", picture: "", closed: false) }
        // GroupInfo shows the id when the 39000 has no name: don't send the id back as one.
        let name = info.name == ref.groupId ? "" : info.name
        return Details(name: name, about: info.about, picture: info.picture, closed: info.isClosed)
    }

    static func removeMemberTags(_ ref: GroupRef, member: String) -> [[String]] {
        [["h", ref.groupId], ["p", member.lowercased()]]
    }

    static func deleteMessageTags(_ ref: GroupRef, messageId: String) -> [[String]] {
        [["h", ref.groupId], ["e", messageId.lowercased()]]
    }

    static func inviteTags(_ ref: GroupRef, code: String) -> [[String]] {
        [["h", ref.groupId], ["code", code]]
    }

    static func deleteGroupTags(_ ref: GroupRef) -> [[String]] { [["h", ref.groupId]] }

    /// What Share sends, the same shape as Android (Ted, nv-parity): the
    /// `nostrvault://group` link, then the address and code on their own
    /// lines for typing into Join a group.
    static func inviteText(name: String, ref: GroupRef, code: String) -> String {
        "Join \(name) in Nostr Vault:\n\(inviteLink(ref: ref, code: code))\n\(ref.canonicalId)\nInvite code: \(code)"
    }

    /// `nostrvault://group?ref=<host'id>&code=<code>`, both percent-encoded.
    static func inviteLink(ref: GroupRef, code: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let enc = { (s: String) in s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s }
        return "nostrvault://group?ref=\(enc(ref.canonicalId))&code=\(enc(code))"
    }

    /// The message ids a 9005 takes out of `ref`'s chat, if it counts: only
    /// from the relay itself or an admin its 39001 lists.
    static func deletedIds(by event: GroupWireEvent, ref: GroupRef, admins: [GroupMember]?,
                           relayKey: GroupRouting.RelayKey) -> [String] {
        guard event.kind == deleteEventKind, event.firstTagValue("h") == ref.groupId else { return [] }
        let trusted: Bool
        if case .known(let key) = relayKey, event.pubkey == key {
            trusted = true
        } else {
            trusted = admins?.contains { $0.pubkey == event.pubkey } == true
        }
        guard trusted else { return [] }
        return event.tags.filter { $0.count >= 2 && $0[0] == "e" }.map { $0[1].lowercased() }
    }
}
