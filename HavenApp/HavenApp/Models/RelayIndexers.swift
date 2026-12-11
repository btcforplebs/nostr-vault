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
}
