import Foundation

/// Walks back through everything a relay holds for one DM read.
///
/// A relay sends only its newest messages for a REQ (500 at most, often
/// fewer) and then EOSE, which used to count as "read it all": anything older
/// was never asked for again. After each EOSE this says where the next, older
/// page starts, until the relay has nothing more.
///
/// Free of app types so `MediaLogicTests` compiles it.
struct DMPageWalk {
    enum Next: Equatable { case done, older(until: Int64) }

    private var until: Int64?
    private var seen = Set<String>()
    /// The biggest page so far: what the relay is known to send at once.
    private var biggest = 0
    private var count = 0
    private var hasNew = false
    private var oldest: Int64?

    mutating func arrived(_ id: String, at time: Int64) {
        // A new message, or a relay that doesn't read `until`.
        if let until, time > until { return }
        count += 1
        if seen.insert(id).inserted { hasNew = true }
        oldest = min(oldest ?? time, time)
    }

    /// EOSE.
    mutating func ended() -> Next {
        defer { count = 0; hasNew = false; oldest = nil }
        guard let oldest else { return .done }
        let limit = biggest
        biggest = max(biggest, count)
        // The oldest second itself again: its other messages may not have fit.
        if hasNew { return step(to: oldest) }
        // Only messages it sent before, with room to spare: nothing is older.
        if count < limit { return .done }
        return step(to: oldest - 1)
    }

    private mutating func step(to time: Int64) -> Next {
        guard time >= 0 else { return .done }
        until = time
        return .older(until: time)
    }
}
