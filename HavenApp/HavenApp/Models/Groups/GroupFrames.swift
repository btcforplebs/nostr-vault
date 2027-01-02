import Foundation

/// A Nostr event as group code reads it, from the JSON object of an `EVENT`
/// frame. Only the fields groups use; signature checks stay in the socket layer.
struct GroupWireEvent: Equatable {
    let id: String
    let pubkey: String
    let createdAt: Int
    let kind: Int
    let tags: [[String]]
    let content: String

    init(id: String, pubkey: String, createdAt: Int, kind: Int, tags: [[String]], content: String) {
        self.id = id.lowercased()
        self.pubkey = pubkey.lowercased()
        self.createdAt = createdAt
        self.kind = kind
        self.tags = tags
        self.content = content
    }

    /// nil when a field is missing or the wrong type, or the id or pubkey
    /// isn't 64 hex. Tags that aren't all strings are dropped, not the event.
    init?(json: [String: Any]) {
        guard let id = json["id"] as? String, let pubkey = json["pubkey"] as? String,
              Self.isHex64(id.lowercased()), Self.isHex64(pubkey.lowercased()),
              let createdAt = (json["created_at"] as? NSNumber)?.intValue,
              let kind = (json["kind"] as? NSNumber)?.intValue,
              let content = json["content"] as? String else { return nil }
        let tags = (json["tags"] as? [Any] ?? []).compactMap { $0 as? [String] }
        self.init(id: id, pubkey: pubkey, createdAt: createdAt, kind: kind, tags: tags, content: content)
    }

    func firstTagValue(_ name: String) -> String? {
        tags.first { $0.count >= 2 && $0[0] == name }?[1]
    }

    static func isHex64(_ s: String) -> Bool {
        s.utf8.count == 64 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

/// The REQ filters and event tags of a NIP-29 group, and what the relay's
/// answers mean. Content (`h`) and metadata (`d`) are separate filters:
/// 39000-39002 carry `d`, and asking for them by `#h` (Android, October)
/// never loaded a single group name.
enum GroupFrames {
    /// Messages asked for at once.
    static let pageSize = 200

    /// Chat history and live messages.
    static func contentFilter(_ ref: GroupRef, limit: Int = pageSize, since: Int? = nil, until: Int? = nil) -> [String: Any] {
        var filter: [String: Any] = ["kinds": [GroupKinds.chat], "#h": [ref.groupId], "limit": limit]
        if let since { filter["since"] = since }
        if let until { filter["until"] = until }
        return filter
    }

    /// Reactions (kind 7) to the chat, deletes taking them back (kind 5)
    /// and admins deleting messages (9005, `GroupAdmin`), in the same REQ as
    /// the chat but a filter of their own, so they never use up the message
    /// history's limit.
    static func reactionFilter(_ ref: GroupRef, limit: Int = 500) -> [String: Any] {
        ["kinds": [GroupKinds.reaction, GroupKinds.deletion, 9005], "#h": [ref.groupId], "limit": limit]
    }

    /// Reactions to these messages, for the ones an older page brought.
    static func reactionsFilter(_ ref: GroupRef, on ids: [String], limit: Int = 500) -> [String: Any] {
        ["kinds": [GroupKinds.reaction], "#h": [ref.groupId], "#e": ids, "limit": limit]
    }

    /// People taken out (9001) and the group being deleted (9008), so a voice
    /// room you no longer belong in ends at once.
    static func removalFilter(_ ref: GroupRef, limit: Int = 20) -> [String: Any] {
        ["kinds": [GroupKinds.removeUser, GroupAdmin.deleteGroupKind], "#h": [ref.groupId], "limit": limit]
    }

    /// A reaction to group message `messageId` by `author` (NIP-25 + NIP-29).
    static func reactionTags(_ ref: GroupRef, messageId: String, author: String, emojiTag: [String]?, content: String) -> [[String]] {
        [["h", ref.groupId], ["e", messageId], ["p", author], ["k", String(GroupKinds.chat)]]
            + CustomEmoji.reactionTags(content: content, emojiTag: emojiTag)
    }

    /// Taking back our reaction `reactionId` (NIP-09, `h`-tagged for the group).
    static func reactionDeleteTags(_ ref: GroupRef, reactionId: String) -> [[String]] {
        [["h", ref.groupId], ["e", reactionId], ["k", String(GroupKinds.reaction)]]
    }

    /// Name, admins and members.
    static func metadataFilter(_ ref: GroupRef) -> [String: Any] {
        ["kinds": [GroupKinds.metadata, GroupKinds.admins, GroupKinds.members], "#d": [ref.groupId]]
    }

    /// Who is in the voice room (39004), in a filter of its own: relay29
    /// refuses a filter that mixes its metadata kinds (39000-39003) with any
    /// other ("blocked: it's not allowed to mix metadata kinds with others"),
    /// and that refusal closed the whole metadata REQ, so no name or member
    /// list ever loaded there.
    static func voiceParticipantsFilter(_ ref: GroupRef) -> [String: Any] {
        ["kinds": [GroupKinds.livekitParticipants], "#d": [ref.groupId]]
    }

    /// The metadata REQ's filters.
    static func metadataFilters(_ ref: GroupRef) -> [[String: Any]] {
        [metadataFilter(ref), voiceParticipantsFilter(ref)]
    }

    /// The relay adding (9000) or removing (9001) `member`, after a join or leave.
    static func membershipFilter(_ ref: GroupRef, member: String, since: Int) -> [String: Any] {
        ["kinds": [GroupKinds.putUser, GroupKinds.removeUser], "#h": [ref.groupId],
         "#p": [member.lowercased()], "since": since]
    }

    static func chatTags(_ ref: GroupRef) -> [[String]] { [["h", ref.groupId]] }

    /// A chat message's tags: the group, and a `p` per person it mentions
    /// (`nostr:npub`/`nprofile`), each once, never yourself. Only groups get
    /// these: in a DM a `p` would change the room (ChatMentionQuery).
    static func chatTags(_ ref: GroupRef, mentioning text: String, me: String) -> [[String]] {
        var seen = Set([me.lowercased()])
        let mentioned = MessageMentions.mentions(in: text).map(\.pubkey).filter { seen.insert($0).inserted }
        return chatTags(ref) + mentioned.map { ["p", $0] }
    }

    static func joinTags(_ ref: GroupRef, code: String?) -> [[String]] {
        var tags = [["h", ref.groupId]]
        if let code = code?.trimmingCharacters(in: .whitespacesAndNewlines), !code.isEmpty {
            tags.append(["code", code])
        }
        return tags
    }

    static func leaveTags(_ ref: GroupRef) -> [[String]] { [["h", ref.groupId]] }

    /// Whether a 9000 adds `member` to `ref`'s group, or a 39002 lists them.
    static func confirmsMember(_ event: GroupWireEvent, ref: GroupRef, member: String) -> Bool {
        let me = member.lowercased()
        let names = event.tags.contains { $0.count >= 2 && $0[0] == "p" && $0[1].lowercased() == me }
        switch event.kind {
        case GroupKinds.putUser: return names && event.firstTagValue("h") == ref.groupId
        case GroupKinds.members: return names && event.firstTagValue("d") == ref.groupId
        default: return false
        }
    }

    // MARK: - Relay answers

    /// An `OK` or `CLOSED` frame.
    enum Answer: Equatable {
        case ok(eventId: String, accepted: Bool, message: String)
        case closed(subscription: String, message: String)
    }

    static func answer(_ frame: [Any]) -> Answer? {
        guard let type = frame.first as? String else { return nil }
        switch type {
        case "OK":
            guard frame.count >= 3, let id = frame[1] as? String, let accepted = frame[2] as? Bool else { return nil }
            return .ok(eventId: id.lowercased(), accepted: accepted, message: frame.count >= 4 ? frame[3] as? String ?? "" : "")
        case "CLOSED":
            guard frame.count >= 2, let sub = frame[1] as? String else { return nil }
            return .closed(subscription: sub, message: frame.count >= 3 ? frame[2] as? String ?? "" : "")
        default: return nil
        }
    }

    /// NIP-01 `auth-required:`: the shared responder signs in and sends the
    /// REQ or EVENT again, so this is not the final answer.
    static func isAuthRequired(_ message: String) -> Bool {
        AuthRequired.asks(message)
    }

    /// The relay's reason as a person reads it. The machine prefix
    /// (`restricted:`, `blocked:`…) is dropped; an empty reason gets a sentence.
    static func reason(_ message: String) -> String {
        var text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if let colon = text.firstIndex(of: ":"),
           text[..<colon].allSatisfy({ $0.isLetter || $0 == "-" }), !text[..<colon].isEmpty {
            text = String(text[text.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        }
        guard !text.isEmpty else { return "The relay turned it down." }
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}

/// One send (a chat message, a join, a leave) to one group relay: every send
/// ends in a state you can see. Sent on `OK true`; failed with the relay's
/// reason on `OK false` or when the socket is gone; failed after `deadline`
/// with no answer. `OK false auth-required:` is not final the first time,
/// because the shared responder signs in and sends it again once.
/// The DM twin is `DMDelivery`.
struct GroupSend: Equatable {
    enum State: Equatable {
        case sending
        case sent
        case failed(String)
    }

    static let deadline: TimeInterval = 10
    static let timedOut = "The group's relay didn't answer."
    static let noConnection = "Not connected to the group's relay."

    let eventId: String
    private(set) var state: State = .sending
    private var authRetried = false

    /// `duplicate:` counts as sent (a resend the relay already has), except
    /// for a create (9007): there it means the id is taken or was deleted
    /// ("duplicate: group already exists"), so the group isn't ours.
    private let duplicateIsSent: Bool

    init(eventId: String, duplicateIsSent: Bool = true) {
        self.eventId = eventId.lowercased()
        self.duplicateIsSent = duplicateIsSent
    }

    /// Feeds one relay answer. Returns the new state when this answer decided
    /// it (later answers and other events' OKs return nil), so the caller acts once.
    /// `willResend`: the socket is signing in and will send it again
    /// (`WebSocketClient.awaitsAuthRetry`); false when nobody will (a bunker
    /// account, a relay outside the sign-in list), so the refusal is final.
    mutating func record(_ answer: GroupFrames.Answer, willResend: Bool = true) -> State? {
        guard state == .sending, case let .ok(id, accepted, message) = answer, id == eventId else { return nil }
        if accepted || (duplicateIsSent && message.lowercased().hasPrefix("duplicate:")) {
            // A resend of an event the relay already has is still sent.
            state = .sent
        } else if GroupFrames.isAuthRequired(message), willResend, !authRetried {
            authRetried = true
            return nil
        } else {
            state = .failed(GroupFrames.reason(message))
        }
        return state
    }

    /// No socket to send on: failed now, not a bubble that stays "sending".
    mutating func disconnected() -> State? {
        guard state == .sending else { return nil }
        state = .failed(Self.noConnection)
        return state
    }

    mutating func expire() -> State? {
        guard state == .sending else { return nil }
        state = .failed(Self.timedOut)
        return state
    }

    /// Ended by the caller with its own reason (a create's sign-in, `GroupCreateSignIn`).
    mutating func fail(_ why: String) -> State? {
        guard state == .sending else { return nil }
        state = .failed(why)
        return state
    }
}

/// A join (kind 9021): joined only once the relay both took the request and
/// added us (a 9000 naming us, or a 39002 listing us). The relay taking the
/// request alone is not membership: a closed group queues it for an admin.
struct GroupJoin: Equatable {
    enum State: Equatable {
        case asking
        /// The relay took the request; waiting for it to add us.
        case requested
        case joined
        /// Out of time after the relay took the request: a closed group
        /// waiting for an admin. Kept as a "Requested" row (`GroupRequestStore`).
        case waiting
        case failed(String)
    }

    /// Longer than a send: the relay answers, then writes the 9000 (about 2 s
    /// on spatia-arcana.com).
    static let deadline: TimeInterval = 20

    private(set) var send: GroupSend
    private(set) var state: State = .asking
    private var memberSeen = false

    init(eventId: String) { send = GroupSend(eventId: eventId) }

    mutating func record(_ answer: GroupFrames.Answer, willResend: Bool = true) -> State? {
        // The relay saying we are already in is joined, not refused.
        if state == .asking, case let .ok(id, false, message) = answer, id == send.eventId,
           Self.isAlreadyMember(message) {
            return advance(.joined)
        }
        guard let s = send.record(answer, willResend: willResend) else { return nil }
        switch s {
        case .sent: return advance(memberSeen ? .joined : .requested)
        case .failed(let why): return advance(.failed(why))
        case .sending: return nil
        }
    }

    /// NIP-01 `duplicate:`, or relay29 v0.5.1's "blocked: already a member"
    /// (same rule as Android's GroupFrames.kt).
    static func isAlreadyMember(_ message: String) -> Bool {
        let m = message.lowercased().trimmingCharacters(in: .whitespaces)
        if m.hasPrefix("duplicate:") { return true }
        let rest = m.hasPrefix("blocked:") ? String(m.dropFirst("blocked:".count)) : m
        return rest.trimmingCharacters(in: .whitespaces) == "already a member"
    }

    /// The relay added us. Membership can arrive before the OK.
    mutating func memberConfirmed() -> State? {
        memberSeen = true
        guard state == .requested || (state == .asking && send.state == .sent) else { return nil }
        return advance(.joined)
    }

    mutating func disconnected() -> State? {
        guard let s = send.disconnected(), case .failed(let why) = s else { return nil }
        return advance(.failed(why))
    }

    /// Out of time: no answer at all is a failure; a request the relay took
    /// but hasn't acted on is waiting for an admin (Logen 2026-12-04: kept
    /// as a "Requested" row on this device, never in the 10009).
    mutating func expire() -> State? {
        switch state {
        case .asking:
            guard let s = send.expire(), case .failed(let why) = s else { return nil }
            return advance(.failed(why))
        case .requested: return advance(.waiting)
        case .joined, .waiting, .failed: return nil
        }
    }

    private mutating func advance(_ next: State) -> State? {
        guard next != state else { return nil }
        state = next
        return next
    }
}
