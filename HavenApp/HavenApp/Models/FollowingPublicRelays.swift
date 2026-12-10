import Foundation

/// The words of Following's public-relays choice, shared by the card and the
/// setting (Logen 2026-12-10). Android and web use the same text.
enum FollowingPublicRelays {
    static let settingLabel = "Also look on public relays (Primal, Snort, btcforplebs)"
    static let settingFooter = "For people you follow who have no relay list. Off, only your own read relays are asked for their notes."

    static func cardText(count: Int) -> String {
        count == 1
            ? "1 person you follow has no relay list. Look for their notes on public relays?"
            : "\(count) people you follow have no relay list. Look for their notes on public relays?"
    }

    /// Seconds after a relay list was asked for before a missing one counts
    /// as "no relay list".
    static let settleSeconds: TimeInterval = 20

    /// How many follows have no usable relay list, or nil while some list
    /// was asked for too recently to tell.
    static func unlistedCount(follows: [String], writeRelays: [String: [String]],
                              askedAt: [String: TimeInterval], unreachable: [String],
                              now: TimeInterval) -> Int? {
        let unlisted = FeedOutboxPlan.unlisted(follows: follows, writeRelays: writeRelays,
                                               unreachableRelays: unreachable)
        let settled = unlisted.allSatisfy { author in
            writeRelays[author] != nil || askedAt[author].map { now - $0 >= settleSeconds } ?? false
        }
        return settled ? unlisted.count : nil
    }
}
