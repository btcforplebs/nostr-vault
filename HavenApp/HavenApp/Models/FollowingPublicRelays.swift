import Foundation

/// The words of Following's public-relays setting (Logen 2026-12-10). On by
/// default since 2026-12-11. Android and web use the same text.
enum FollowingPublicRelays {
    static let settingLabel = "Also look on public relays (Primal, Snort, btcforplebs)"
    static let settingFooter = "For people you follow who have no relay list. Off, only your own read relays are asked for their notes."
}
