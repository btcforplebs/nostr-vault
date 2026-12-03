import Foundation

/// Following and Discover are never a blank screen (Logen 2026-12-03
/// ee12548d; NV_FIRST_RUN_APPLE_2026_12_03 cause 7: Discover sat blank for
/// over 72 s after the guide's last card). While anything loads they show
/// loading rows; with nothing loaded they say so, try again by themselves a
/// few times, and offer "Try again". Android twin: FeedRetryRule.kt (owed).
enum FeedRetryRule {
    enum Screen: Equatable {
        /// Posts to show: the feed.
        case feed
        /// Nothing yet, still loading: loading rows.
        case loading
        /// Nothing loaded and nothing loading: the retry screen.
        case retry
    }

    /// Feeds this rule covers. Others keep their own empty states (DVM
    /// feeds, Hashtags, Media, Reels, Music).
    static func covers(_ mode: FeedMode) -> Bool {
        mode == .following || mode == .discovery
    }

    static func screen(hasPosts: Bool, loading: Bool) -> Screen {
        if hasPosts { return .feed }
        return loading ? .loading : .retry
    }

    /// Automatic tries before it waits for "Try again".
    static let autoTries = 6

    /// Wait before automatic try `attempt` (1 = first): 4, 8, 16, then 30 s.
    static func delay(attempt: Int) -> TimeInterval {
        let step = max(attempt, 1) - 1
        return min(4 * pow(2, Double(min(step, 10))), 30)
    }

    /// Whether another automatic try is due after `done` of them.
    static func triesAgain(done: Int) -> Bool { done < autoTries }

    static let title = "No posts yet"
    static let retryingText = "Still looking for posts. Trying again…"
    static let stoppedText = "Your relays didn't send any posts. Check your connection and try again."
    static let tryAgain = "Try again"
}
