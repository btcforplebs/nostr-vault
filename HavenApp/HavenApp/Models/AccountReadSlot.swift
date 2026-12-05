import Foundation

/// One account's background read (the Emoji page's list and its Find
/// sets): whose it is, whether one is running, and when the last began.
/// A switch starts the slot over, so a read still running for the account
/// left neither blocks the new account's read nor ages it (V-A7: the Emoji
/// page spun forever or showed nothing after a switch).
struct AccountReadSlot {
    private(set) var owner = ""
    private(set) var running = false
    private(set) var lastStart = Date.distantPast

    /// The active account is `account`. True when that is a change: the
    /// caller clears what it showed for the account left.
    mutating func arrive(_ account: String) -> Bool {
        guard account != owner else { return false }
        owner = account
        running = false
        lastStart = .distantPast
        return true
    }

    /// Whether a read may start: none running and the last began at least
    /// `reuseFor` ago, or `force`.
    func isDue(now: Date = Date(), reuseFor: TimeInterval, force: Bool = false) -> Bool {
        force || (!running && now.timeIntervalSince(lastStart) >= reuseFor)
    }

    mutating func start(now: Date = Date()) {
        running = true
        lastStart = now
    }

    /// A read for `account` ended. True when it is still this slot's
    /// account, so its answer may be shown.
    mutating func finish(for account: String) -> Bool {
        guard account == owner else { return false }
        running = false
        return true
    }
}
