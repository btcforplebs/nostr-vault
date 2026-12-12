import Foundation

/// The one switch between the engine's loading and the app's own (lane
/// A-X2). While the engine runs, it picks the relays and pages back for
/// every feed, profile and relay list. While it is down (boot, an import, a
/// stop) or can't answer, these old paths run instead, and only then:
///
///  - Following-likes (any account, Articles / Polls / Media on Following):
///    the app's outbox plan (`FeedOutboxPlan`, `refreshOutboxPlan`).
///  - Profile older pages: the per-relay cursors (`ProfilePagingCursors`,
///    `ProfileFeedLoader.loadOlderProfileNotes`, #3489).
///  - Relay lists: `fetchRelayList`'s socket per relay, warmed by the
///    relay_lists / outbox_relays / dm_relay_lists JSON files.
///  - Thread and parents: the author-inbox sockets and the unknown-author
///    fetch (Tron #3527 should-fix 3).
///
/// Every one of them checks `active`, so they can be cut together once a
/// stopped engine means "the Vault only".
enum EngineFallback {
    /// The engine can't answer now: the old paths run.
    @MainActor static var active: Bool { !EngineLoads.running }
}
