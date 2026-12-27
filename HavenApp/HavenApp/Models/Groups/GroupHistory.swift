import Foundation

/// How far back a group's messages have been read from its relay, and the
/// page being asked for now. The relay's first answer is its newest messages
/// only. Pure, so `MediaLogicTests` compiles it.
struct GroupHistory {
    /// Sub id of the page on its way.
    private(set) var asking: String?
    private var walk = DMPageWalk()
    private var until: Int64?
    /// Messages missed while the connection was down, more than the relay
    /// sent at once: the pages between go first, up to one we have.
    private var fillsGap = false
    private var metKnown = false
    private var pages = 0
    /// A relay that makes up messages without end.
    private static let mostGapPages = 50

    /// The live subscription's answer, until its EOSE.
    private var liveOldest: Int64?
    private var liveMetKnown = false

    // MARK: - The live subscription

    /// It is asked again after every reconnect.
    mutating func reconnected() { liveOldest = nil; liveMetKnown = false }

    mutating func liveArrived(at time: Int64, isKnown: Bool) {
        liveOldest = min(liveOldest ?? time, time)
        if isKnown { liveMetKnown = true }
    }

    /// EOSE of the live subscription. `hadMessages`: this was not its first
    /// answer. True when messages are missing between its page and ours.
    mutating func liveEnded(hadMessages: Bool) -> Bool {
        defer { reconnected() }
        guard hadMessages, !liveMetKnown, let liveOldest else { return false }
        fillsGap = true
        metKnown = false
        pages = 0
        walk = DMPageWalk()
        until = liveOldest
        return true
    }

    // MARK: - Older pages

    /// The `until` of the next page. `oldest`: the oldest message held.
    mutating func ask(_ sub: String, oldest: Int64) -> Int64 {
        asking = sub
        let from = until ?? oldest
        until = from
        return from
    }

    mutating func arrived(_ id: String, at time: Int64, isKnown: Bool) {
        walk.arrived(id, at: time)
        // The second the page starts at is one we have.
        if isKnown, let until, time < until { metKnown = true }
    }

    enum Next: Equatable { case nothingOlder, mayHaveOlder, askNow }

    /// EOSE of the page.
    mutating func ended() -> Next {
        asking = nil
        pages += 1
        let next = walk.ended()
        if fillsGap {
            if case .older(let time) = next, !metKnown, pages < Self.mostGapPages {
                until = time
                return .askNow
            }
            // Back to the oldest message of all.
            fillsGap = false
            until = nil
            walk = DMPageWalk()
            return .mayHaveOlder
        }
        guard case .older(let time) = next else { return .nothingOlder }
        until = time
        return .mayHaveOlder
    }

    /// No answer, or a refusal: the same page can be asked for again.
    mutating func gaveUp() { asking = nil }
}
