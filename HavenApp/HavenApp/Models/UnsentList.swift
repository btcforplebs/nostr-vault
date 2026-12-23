import Foundation

/// A list signed here that the vault holds and no relay took yet
/// (RESEARCH/NV_REFUSED_FOLLOW_LISTS_APPLE_WEB_2026_12_23.md). It is sent
/// again only while no other device has changed the list since the one it was
/// built on, so it never replaces their change.
struct UnsentList: Codable {
    /// One signed list whose change is in this one, and what the relays said
    /// to it. "No relay took it" can also mean that the answer got lost.
    struct Part: Codable, Equatable {
        let id: String
        /// A follow or unfollow; else a restore, merge or nuclear unfollow.
        let tap: Bool
        /// Relays that got it and didn't clearly say no.
        private(set) var mayHaveIt: Set<String> = []
        /// Being sent. Saved before each send, so after a relaunch it means
        /// the app closed before the answers were in (`cutOff`).
        private(set) var sending = false
        private(set) var cutOff = false

        init(id: String, tap: Bool) {
            self.id = id
            self.tap = tap
        }

        /// A relay may have it although none said yes.
        var inDoubt: Bool { sending || cutOff || !mayHaveIt.isEmpty }

        /// `overlapping`: another send of it is still under way.
        mutating func send(overlapping: Bool) {
            if sending && !overlapping { cutOff = true }
            sending = true
        }

        /// No relay said yes. An earlier doubt about a relay ends only with
        /// that relay's own clear no. After a send that was cut off, that is
        /// every relay.
        mutating func refused(_ answers: RelayAnswers, stillSending: Bool) {
            sending = stillSending
            mayHaveIt = mayHaveIt.subtracting(answers.saidNo).union(answers.mayHaveIt)
            guard answers.asked != nil else { cutOff = true; return }
            if cutOff { mayHaveIt.formUnion(answers.neverReached) }
            cutOff = false
        }

        /// A relay sent it back.
        mutating func seen() { mayHaveIt.insert("seen") }
    }

    let event: NostrEvent
    /// The date of the list on the relays it was built on; 0: there was none.
    /// Not `event`'s own date: with this device's clock ahead, a list made
    /// later on another device can still be dated before `event`.
    private(set) var builtOn: Int64
    /// The unsent lists signed here before it, by id: a relay that takes one
    /// of those late has no other device's change.
    let includes: [String]
    /// That relay list's tags, when every change since is a follow or
    /// unfollow tap: those go on top of a newer list instead of being given
    /// up (Logen 2026-12-03, FollowSendRetry). Nil once a restore, merge or
    /// nuclear unfollow is in it: that is dropped or sent whole.
    private(set) var tappedFrom: [[String]]?
    /// The lists whose changes are in it, oldest first, itself last. Fewer
    /// than `includes`: one that was set aside is no part of a later list.
    private(set) var parts: [Part]

    /// `was`: the list unsent so far. Built on that one, this keeps its base,
    /// as the relays never had that list either. `tap`: a follow or unfollow.
    init(_ event: NostrEvent, on base: NostrEvent?, was: UnsentList? = nil, tap: Bool = false) {
        self.event = event
        includes = was.map { $0.includes + [$0.event.id] } ?? []
        let part = Part(id: event.id, tap: tap)
        if let was, was.event.id == base?.id {
            builtOn = was.builtOn
            tappedFrom = tap ? was.tappedFrom : nil
            parts = was.parts + [part]
        } else {
            builtOn = base?.created_at ?? 0
            tappedFrom = tap ? base?.tags ?? [] : nil
            parts = [part]
        }
    }

    /// Whether the change made in list `id` is in this one.
    func carries(_ id: String) -> Bool { parts.contains { $0.id == id } }

    /// Whether another device may have seen one of its changes, and undone it.
    var inDoubt: Bool { parts.contains(where: \.inDoubt) }

    mutating func update(_ id: String, _ change: (inout Part) -> Void) {
        guard let index = parts.firstIndex(where: { $0.id == id }) else { return }
        change(&parts[index])
    }

    /// A relay took `earlier`, a list this one was built on: only the changes
    /// made since are still unsent.
    mutating func tookEarlier(_ earlier: NostrEvent) {
        guard earlier.id != event.id, let index = parts.firstIndex(where: { $0.id == earlier.id }) else { return }
        parts.removeFirst(index + 1)
        builtOn = earlier.created_at
        tappedFrom = parts.allSatisfy(\.tap) ? earlier.tags : nil
    }

    /// Whether `newest`, the newest copy the relays sent, is a change made
    /// elsewhere since.
    func isReplaced(by newest: NostrEvent?) -> Bool {
        guard let newest, newest.id != event.id, !includes.contains(newest.id) else { return false }
        return newest.created_at > builtOn
    }

    /// `tags`, a list made on `newest`, with the unsent taps on top when
    /// `newest` replaced this list; else `tags` as they are. Never taps in
    /// doubt: `newest` may be where the person undid them.
    func puttingTaps(on newest: NostrEvent?, tags: [[String]]) -> [[String]] {
        guard let tappedFrom, !inDoubt, isReplaced(by: newest) else { return tags }
        return ListMerge.contactEdit(base: tags, before: tappedFrom, after: event.tags)
    }

    enum Check: Equatable {
        case send
        /// Not enough relays answered to know.
        case wait
        case replaced
    }

    /// Whether it may be sent again. `base`: what an edit made now would
    /// build on (ListMerge), so "enough answered" is the same rule. One relay
    /// with a newer list is enough to stop.
    func check(newest: NostrEvent?, base: ListMerge.EditBase<NostrEvent>) -> Check {
        if isReplaced(by: newest) { return .replaced }
        switch base {
        case .list, .none: return .send
        case .unknown, .noRelayList: return .wait
        }
    }

    /// Where a list signed here ended up.
    enum State {
        case sent
        /// Waiting, in this list: itself, or a later one built on it.
        case notSent(UnsentList)
        case replaced
    }

    /// How Send again went.
    enum SendAgain: Equatable {
        case sent, notSent, replaced, unknown, otherAccount
    }

    static let notSentMessage = "Your vault has it, but no relay took it yet"
    static let tapsDroppedMessage = "Your list changed on another device, so your last follow change may not be in it. Please check."

    static func message(_ result: SendAgain, kind: Int) -> String {
        let name = ListShrinkRule.name(kind)
        switch result {
        case .sent: return "Sent."
        case .notSent: return notSentMessage
        case .replaced: return "Your \(name) changed on another device since, so this version wasn't sent. It's still in List backups."
        case .unknown: return "Not enough of your relays answered, so your newest \(name) can't be checked. Nothing was sent. Try again in a moment."
        case .otherAccount: return "This list belongs to another account. Switch to it first."
        }
    }
}
