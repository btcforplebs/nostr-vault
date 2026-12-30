import CoreGraphics
import Foundation

/// The Feed never moves the reader on its own (Logen 2026-11-04): a load
/// that ends while they are scrolled down leaves them there, and with
/// Auto-load on, new posts go in above while they stay on the post they were
/// reading. Only at the top does the feed jump or simply grow upward.
enum FeedStayPut {
    /// A finished load (refresh, feed switch, cold start) goes back to the top
    /// only when the reader is still there.
    static func scrollsToTopAfterLoad(isAtTop: Bool) -> Bool { isAtTop }

    /// A jump to the top only scrolls a list that isn't there already. An
    /// animated scroll to where the list is never reports its end, and post
    /// taps were dropped for as long as it seemed to run. `offset` is nil
    /// where the list's place isn't reported: it scrolls as before.
    static func scrollsToTop(offset: CGFloat?) -> Bool { offset.map { $0 > 0.5 } ?? true }

    /// Whether waiting posts go in by themselves now: Auto-load on, some
    /// waiting, no load running, no tapped post open (posts added above would
    /// push it off its landing line). Where the reader is no longer matters.
    static func autoLoads(enabled: Bool, waiting: Int, isLoading: Bool, postOpen: Bool) -> Bool {
        enabled && waiting > 0 && !isLoading && !postOpen
    }

    /// Below the top, the post being read is kept on screen when posts go in above it.
    static func keepsReading(isAtTop: Bool) -> Bool { !isAtTop }

    /// A post opened in place keeps its place when the cards around it are
    /// regrouped, if the reader is with it: below the top, where the feed
    /// grows downward instead, and with at least half of what fits on screen
    /// of the post showing. With less, the page is left alone.
    static func holdsOpenPost(top: CGFloat, height: CGFloat, viewportHeight: CGFloat, isAtTop: Bool) -> Bool {
        let shows = min(top + height, viewportHeight) - max(top, 0)
        return keepsReading(isAtTop: isAtTop) && height > 0 && shows >= min(height, viewportHeight) / 2
    }

    /// At the top, posts going in drop in from behind the top bar and push the
    /// feed down (Logen 2026-11-05). Below the top they go in without moving,
    /// so the post being read stays still.
    static func dropsIn(isAtTop: Bool) -> Bool { isAtTop }

    /// The floating "New Posts" pill (Logen 2026-11-28): IF the reader is at
    /// the top AND Auto-load is on, THEN it never shows; new posts just land
    /// at the top. That holds even while a tapped post is open: the posts
    /// wait without a pill and go in when it closes. Scrolled down or
    /// Auto-load off, it shows as before whenever posts are waiting, unless
    /// it is switched off in Appearance settings.
    static func showsNewPostsPill(pillSetting: Bool, waiting: Int, autoLoad: Bool, isAtTop: Bool) -> Bool {
        pillSetting && waiting > 0 && !(autoLoad && isAtTop)
    }
}
