import Foundation

/// Whether a message to a group chat (DMRoom) got to everyone in it: each
/// member's relays are tallied the way a one-to-one message is (DMDelivery:
/// sent once one of theirs takes it), and the message is sent only when it
/// got to every member. Anyone it missed is named, and Try again sends to
/// them alone, so nobody in the room is dropped without a word (plan §4).
/// Android twin: data/model/dm/DMRoomDelivery.kt.
struct DMRoomDelivery {
    enum Outcome: Equatable {
        case delivered
        /// The members it didn't reach, in room order, and why (for the first of them).
        case failed(missed: [String], why: String)
    }

    private let members: [String]
    private var each: [String: DMDelivery] = [:]
    private var settled: [String: DMDelivery.Outcome] = [:]
    private(set) var outcome: Outcome?

    /// `earlier`: a second round (DMRelayRefresh rule 7), for the members
    /// the first one missed: how many relays each was already sent to, and
    /// why that failed. A member with no relay left keeps that reason.
    init(relayCounts: [(member: String, relays: Int)], earlier: [String: (relays: Int, why: String)] = [:]) {
        members = relayCounts.map(\.member)
        for (member, relays) in relayCounts {
            if relays == 0, let first = earlier[member] {
                settled[member] = .failed(first.why)
                continue
            }
            let tally = DMDelivery(relayCount: relays, earlier: earlier[member]?.relays ?? 0)
            if let done = tally.outcome { settled[member] = done } else { each[member] = tally }
        }
        decide()
    }

    /// Why `member` was missed, once the message is decided (nil: they got it).
    func reason(for member: String) -> String? {
        if case .failed(let why)? = settled[member] { return why }
        return nil
    }

    /// One of `member`'s relays answered. Returns the outcome only on the
    /// answer that decides the whole message.
    mutating func record(_ member: String, accepted: Bool) -> Outcome? {
        guard outcome == nil, var tally = each[member] else { return nil }
        if let done = tally.record(accepted: accepted) {
            settled[member] = done
            each[member] = nil
        } else {
            each[member] = tally
        }
        return decide()
    }

    /// The deadline passed: every member still waiting counts as missed.
    mutating func expire() -> Outcome? {
        guard outcome == nil else { return nil }
        for (member, var tally) in each {
            settled[member] = tally.expire() ?? .failed(DMDelivery.timedOut)
        }
        each.removeAll()
        return decide()
    }

    @discardableResult
    private mutating func decide() -> Outcome? {
        guard outcome == nil, each.isEmpty else { return nil }
        let missed = members.filter { settled[$0] != .delivered }
        if missed.isEmpty {
            outcome = .delivered
        } else if case .failed(let why)? = settled[missed[0]] {
            outcome = .failed(missed: missed, why: why)
        } else {
            outcome = .failed(missed: missed, why: DMDelivery.timedOut)
        }
        return outcome
    }

    /// How many of a member's own relays a wrap went to: their message
    /// inbox, else their relay list's inbox. When they have neither, the wrap
    /// still goes to the sender's own write relays (DMSendRelays.pick), but
    /// they never read those, so a relay there taking it reaches nobody and
    /// is not counted (B6, Tron).
    static func theirRelayCount(dmInbox: [String]?, inbox: [String]?) -> Int {
        DMSendRelays.pick(dmInbox: dmInbox, inbox: inbox, ownWrite: []).count
    }

    /// Whether Try again is offered. In a group chat only while this run
    /// still knows whom the message missed; otherwise it would go to everyone
    /// again (Remove only).
    static func mayRetry(inRoom: Bool, hasResend: Bool) -> Bool { !inRoom || hasResend }

    /// "Not delivered to Bob: …" / "Not delivered to Bob and 2 others: …".
    /// `why` is DMDelivery's text, which starts "Not delivered: ".
    static func text(missed names: [String], why: String) -> String {
        let reason = why.hasPrefix("Not delivered: ") ? String(why.dropFirst("Not delivered: ".count)) : why
        let who = names.count <= 1 ? (names.first ?? "") : "\(names[0]) and \(names.count - 1) other\(names.count == 2 ? "" : "s")"
        return "Not delivered to \(who): \(reason)"
    }
}
