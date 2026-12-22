import Foundation

/// When the last DM catch-up from outside relays ran, to space out automatic
/// ones. Where a read starts is each relay's own mark (`DMRelayMark`).
///
/// It used to be one timestamp for every account, moved to "now" whenever a
/// fetch ended, reached or not. Account B then started from account A's last
/// fetch and never got its older NIP-04 DMs, and opening the app offline moved
/// the mark past messages no relay had sent yet. Now each account has its
/// own, and a fetch moves it only when at least one relay finished answering
/// (EOSE). It moves to when the fetch started, not when it ended, so a
/// message published during the fetch is asked for again next time.
struct DMCatchUp: Equatable {
    static let legacyKey = "com.haven.dm.lastExternalFetchTimestamp"

    static func key(account: String) -> String { "\(legacyKey).\(account)" }

    static var now: Int64 { Int64(Date().timeIntervalSince1970) }

    /// A mark later than now was saved while the device clock ran ahead. It
    /// would hold every fetch back until that date, so it counts as none.
    static func believable(_ mark: Int64, now: Int64 = DMCatchUp.now) -> Int64 { mark > now ? 0 : mark }

    let account: String
    let startedAt: Int64
    private(set) var relaysFinished = 0

    init(account: String, startedAt: Int64) {
        self.account = account
        self.startedAt = startedAt
    }

    /// A relay sent EOSE: it has answered everything it holds.
    mutating func relayFinished() { relaysFinished += 1 }

    /// The mark to save when the fetch is over.
    func nextMark(previous: Int64) -> Int64 {
        relaysFinished > 0 ? max(previous, startedAt) : previous
    }
}
