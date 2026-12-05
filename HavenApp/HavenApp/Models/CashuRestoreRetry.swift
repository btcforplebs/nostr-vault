import Foundation

/// When to read the Vault again after a restore found it not answering
/// (`CashuRestoreOutcome.cantReachVault`). At launch the relay reports
/// running some seconds before the Vault answers queries (about 22 s on an
/// iPhone sim), so the first read usually fails. Nothing else retries it until
/// the next relay start, account switch or mesh copy. Backs off 5, 10, 20, 40
/// then 60 s, and gives up after `maxAttempts` (315 s in all). The syncer
/// resets the count on each relay start and account switch.
enum CashuRestoreRetry {
    static let maxAttempts = 8

    /// The wait before retry number `attempt` (1-based), or nil to stop.
    static func delay(attempt: Int) -> TimeInterval? {
        guard attempt >= 1, attempt <= maxAttempts else { return nil }
        return min(60, 5 * pow(2, Double(attempt - 1)))
    }
}
