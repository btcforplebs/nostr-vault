import Foundation

/// Walks back through everything a relay holds for one read.
///
/// A relay sends only its newest messages for a REQ (500 at most, often
/// fewer) and then EOSE, which used to count as "read it all": anything older
/// was never asked for again. After each EOSE this says where the next, older
/// page starts, until the relay has nothing more.
///
/// A page can also hold messages that arrive while it is being read. NIP-17
/// sets their times back by up to two days, so one can look older than all
/// the rest. Starting the next page there would skip everything in between,
/// so pages overlap: at least one message, and a quarter of the page.
///
/// Free of app types so `MediaLogicTests` compiles it.
struct DMPageWalk {
    enum Next: Equatable { case done, older(until: Int64) }

    private var until: Int64?
    private var seen = Set<String>()
    /// What the relay is known to send at once, new arrivals left out.
    private var limit = 0

    // The page being read.
    private var count = 0
    private var hasNew = false
    private var oldest: Int64?
    /// Its times without any that a later one is above. Stored messages come
    /// newest first, so a time that is followed by a higher one is not where
    /// the relay had got to.
    private var falling: [Int64] = []

    mutating func arrived(_ id: String, at time: Int64) {
        // A new message, or a relay that doesn't read `until`.
        if let until, time > until { return }
        count += 1
        if seen.insert(id).inserted { hasNew = true }
        oldest = min(oldest ?? time, time)
        while let last = falling.last, last < time { falling.removeLast() }
        falling.append(time)
    }

    /// EOSE.
    mutating func ended() -> Next {
        defer { cutShort() }
        guard let oldest else { return .done }
        if hasNew {
            // The last ones may have arrived just now: nothing after them says so.
            let mayBeLive = max(1, count / 4)
            limit = max(limit, count - mayBeLive)
            return step(to: falling[max(0, falling.count - 1 - mayBeLive)])
        }
        // Only messages it sent before, so none arrived just now. With room
        // to spare: nothing is older.
        if count < limit { return .done }
        limit = max(limit, count)
        // The oldest second itself again: its other messages may not have fit.
        return step(to: oldest == until ? oldest - 1 : oldest)
    }

    /// The page got no EOSE and is asked for again: what came of it says
    /// nothing about how much the relay sends at once.
    mutating func cutShort() { count = 0; hasNew = false; oldest = nil; falling = [] }

    private mutating func step(to time: Int64) -> Next {
        guard time >= 0 else { return .done }
        until = time
        return .older(until: time)
    }
}
