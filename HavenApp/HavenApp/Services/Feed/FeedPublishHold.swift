import Foundation

/// A short pause on the feed's note flushes while a thread page slides in.
///
/// Each flush re-filters the whole feed (`recomputeFilteredNotes`) and
/// publishes it on the main thread. One landing inside the push dropped the
/// slide's frames by 30-100 ms (RESEARCH NV_THREADED_TAP_ANIMATION
/// 2026-12-11). Notes keep arriving into the buffer meanwhile; the flush runs
/// once, when the hold ends. The first load is never held.
@MainActor
enum FeedPublishHold {
    /// Push, about 0.2 s to its first frame, then about 0.5 s of slide.
    static let pushLength: TimeInterval = 0.8

    private static var until: Date?

    /// Holds flushes for `seconds` from now (never shortens a longer hold).
    static func hold(for seconds: TimeInterval = pushLength) {
        let end = Date().addingTimeInterval(seconds)
        if let until, until > end { return }
        until = end
    }

    /// Seconds left on the hold, or nil when flushes may run.
    static var remaining: TimeInterval? {
        guard let until else { return nil }
        let left = until.timeIntervalSinceNow
        if left <= 0 { self.until = nil; return nil }
        return left
    }
}
