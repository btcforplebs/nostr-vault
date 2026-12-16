import Foundation

/// What the feed lets go of when iOS backgrounds the app or warns about
/// memory (FeedService.trimForBackground / trimForMemoryWarning).
///
/// The saved copy of each feed you switched away from (`modeCaches`) and of
/// each account you visited (`accountSnapshots`) were never evicted: a long
/// session hopping feeds, sub-modes and accounts kept them all, and a
/// suspended app that big is the first one iOS ends. The ones that matter
/// on a cold launch are on disk as well, and come back from there.
enum FeedMemoryTrim {
    /// Feed copies kept in memory when the app goes to the background: the
    /// newest few, so switching between the usual feeds stays instant.
    static let backgroundModeCacheKeep = 3

    /// The feed copies to keep, by key: the `keep` newest of those still
    /// young enough to be shown. `maxAge` gives each key's limit
    /// (FeedSpeedPolicy.modeCacheMaxAge); an older copy is never shown, so
    /// it goes whatever `keep` says. Ties on age keep the smaller key, so
    /// the answer never depends on dictionary order.
    static func modeCacheKeysToKeep(
        capturedAt: [String: Date],
        now: Date,
        keep: Int,
        maxAge: (String) -> TimeInterval
    ) -> Set<String> {
        guard keep > 0 else { return [] }
        let fresh = capturedAt.filter { now.timeIntervalSince($0.value) < maxAge($0.key) }
        let newest = fresh.sorted {
            if $0.value != $1.value { return $0.value > $1.value }
            return $0.key < $1.key
        }
        return Set(newest.prefix(keep).map(\.key))
    }

    /// The feed named in a mode-cache key ("account|feed" or
    /// "account|feed|scope"), or nil for a key of another shape. The
    /// account part may be empty; an npub never holds "|".
    static func feedName(inModeCacheKey key: String) -> String? {
        let parts = key.split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return nil }
        return String(parts[1])
    }

    /// Account snapshots to drop: all but the account on screen. Each was
    /// written to disk when it was taken (captureSnapshot), and an account
    /// switch falls back to that file (applyDiskSnapshot).
    static func accountSnapshotKeysToDrop(_ keys: some Sequence<String>, current: String) -> [String] {
        keys.filter { $0 != current }
    }
}
