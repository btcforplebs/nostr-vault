import Foundation

/// Which answer still counts when something can be asked again before the
/// first answer is in, such as picking a second cover while the first loads.
/// Only the newest one does.
struct LatestAsk: Equatable {
    private var newest = 0
    /// The newest ask has no answer yet.
    private(set) var isWaiting = false

    /// A new ask; the ones before it no longer count.
    mutating func begin() -> Int {
        newest += 1
        isWaiting = true
        return newest
    }

    /// Whether the answer to `ask` still counts. If it does, the wait is over.
    mutating func answered(_ ask: Int) -> Bool {
        guard isWaiting, ask == newest else { return false }
        isWaiting = false
        return true
    }

    /// Nothing asked so far counts any more.
    mutating func drop() {
        newest += 1
        isWaiting = false
    }
}
