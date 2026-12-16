import Foundation

/// When the mini player lets go of what it holds (L12, Android twin
/// MiniPlayerEnd.kt #3075). A clip or live stream plays once: when it ends,
/// or fails as the last thing queued, it leaves the mini player. Before, a
/// stream whose host stopped sat in the bar for ever, paused, with "play"
/// doing nothing. Songs stay for the queue.
enum MiniPlayerEnd {
    static func shouldClear(isVideo: Bool, isLive: Bool, ended: Bool, failed: Bool) -> Bool {
        (isVideo || isLive) && (ended || failed)
    }
}
