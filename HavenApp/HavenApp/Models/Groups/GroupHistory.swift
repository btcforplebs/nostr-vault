import Foundation

/// How far back a group's messages have been read from its relay, and the
/// page being asked for now. The relay's first answer is its newest messages
/// only. Pure, so `MediaLogicTests` compiles it.
///
/// What is still to be read is a list of stretches: each starts at a time and
/// goes down to where the messages we have begin again. Which messages we
/// happen to have says nothing about that: one of a page that was cut short,
/// or your own written offline, can sit in the middle of what is missing.
struct GroupHistory {
    private struct Stretch {
        /// Nil: down to the group's first message.
        let floor: Int64?
        var until: Int64
        var walk = DMPageWalk()
    }

    /// Oldest first. More were missed while the connection was down than the
    /// relay sent at once: one more stretch, on top of any still unread.
    private var unread: [Stretch] = []
    /// The group's first message has been read.
    private var reachedStart = false

    /// Sub id of the page on its way, and the stretch it is of.
    private(set) var asking: String?
    private var askingAt = 0
    /// The connection the page was asked on is gone.
    private(set) var askingIsLost = false
    private var pages = 0
    /// Without a break, for a relay that makes up messages without end. The
    /// reader's scrolling goes on from there.
    private static let mostGapPages = 50

    /// The live subscription since its last EOSE.
    private var live = DMPageWalk()
    private var liveNewest: Int64?
    /// Everything up to here has been read, or is in `unread`.
    private var newest: Int64?
    /// This connection's answer is in: what comes now is new.
    private var answered = false

    /// Messages between two we have are missing.
    var hasGap: Bool { unread.last?.floor != nil }

    // MARK: - The live subscription

    /// It is asked again after every reconnect.
    mutating func reconnected() {
        // Up to here nothing was missed. An answer that was cut short says
        // nothing about what is older than it.
        if answered, let liveNewest { newest = max(newest ?? liveNewest, liveNewest) }
        answered = false
        startLive()
        askingIsLost = asking != nil
    }

    /// `now`: a clock that runs ahead must not hide what comes after it.
    mutating func liveArrived(_ id: String, at time: Int64, now: Int64 = Int64(Date().timeIntervalSince1970)) {
        live.arrived(id, at: time)
        liveNewest = max(liveNewest ?? 0, min(time, now))
    }

    /// EOSE of the live subscription. True when messages are missing between
    /// its page and ours.
    mutating func liveEnded() -> Bool {
        defer { startLive(); answered = true }
        guard let liveNewest else { return hasGap }
        let before = newest
        newest = max(before ?? liveNewest, liveNewest)
        guard case .older(let until) = live.ended() else { return hasGap }
        if let before {
            guard liveNewest > before, until >= before else { return hasGap }
            unread.append(Stretch(floor: before, until: until))
            pages = 0
        } else if unread.isEmpty {
            unread = [Stretch(floor: nil, until: until)]
        }
        return hasGap
    }

    private mutating func startLive() { live = DMPageWalk(); liveNewest = nil }

    // MARK: - Older pages

    /// The `until` of the next page: gaps first, the newest one before any.
    /// `oldest`: the oldest message held, for when the live subscription has
    /// not said where to start.
    mutating func ask(_ sub: String, oldest: Int64) -> Int64 {
        if unread.isEmpty { unread = [Stretch(floor: nil, until: oldest)] }
        asking = sub
        askingIsLost = false
        askingAt = unread.count - 1
        return unread[askingAt].until
    }

    mutating func arrived(_ id: String, at time: Int64) {
        guard asking != nil else { return }
        unread[askingAt].walk.arrived(id, at: time)
    }

    enum Next: Equatable { case nothingOlder, mayHaveOlder, askNow }

    /// EOSE of the page.
    mutating func ended() -> Next {
        guard asking != nil else { return .mayHaveOlder }
        asking = nil
        askingIsLost = false
        pages += 1
        let floor = unread[askingAt].floor
        if case .older(let until) = unread[askingAt].walk.ended(), until >= floor ?? 0 {
            unread[askingAt].until = until
        } else {
            if floor == nil { reachedStart = true }
            unread.remove(at: askingAt)
        }
        if hasGap, pages < Self.mostGapPages { return .askNow }
        pages = 0
        return unread.isEmpty && reachedStart ? .nothingOlder : .mayHaveOlder
    }

    /// No answer, or a refusal: the same page can be asked for again.
    mutating func gaveUp() {
        if asking != nil { unread[askingAt].walk.cutShort() }
        asking = nil
        askingIsLost = false
    }
}
