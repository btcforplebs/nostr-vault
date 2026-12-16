import Foundation

/// The relays that index every account's lists (kinds 10002, 10050, 3 and
/// the rest): asked besides the app's own relays when a list is looked up,
/// and the two whose answers settle "this account has none"
/// (`RelayDraft.settled`). One list for the whole app, the same two as the
/// engine's directory (haven-go `relay_directory.go` `directoryIndexers`).
/// index.hzrd149.com left 2026-12-05 (LAUNCH-2): it keeps only its web of
/// trust, never settled a "none", and timed out on look-ups.
enum RelayIndexers {
    static let all = ["wss://purplepag.es", "wss://user.kindpag.es"]

    /// Asked for the owner's own lists in Settings › Relays: the two above
    /// plus relay.primal.net, where many accounts' lists live. Primal never
    /// settles a "none" (it is not in `all`); it only finds more copies.
    static let ownListLookups = all + ["wss://relay.primal.net"]

    /// How long Settings › Relays waits for the owner's lists. user.kindpag.es
    /// takes about 7.4 s to answer "none" for an account with no list
    /// (measured 2026-12-16), so 6 s never settled one and the list could
    /// never be published.
    static let ownListTimeout: TimeInterval = 10

    /// After the first copy of an owner's list arrives, how long the lookup
    /// still waits for a newer one before it ends (Logen 98fe1822: a list
    /// found anywhere is known, no waiting for silent indexers).
    static let ownListFoundGrace: TimeInterval = 1.5
}
