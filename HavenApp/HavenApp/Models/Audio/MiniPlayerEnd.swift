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

/// What the mini player does when a stream window or PiP starts or stops
/// showing its live video (Logen 2026-12-11: "slight audio glitch" on
/// minimize and reopen). Every change used to load the stream again, which
/// cut the sound and rejoined the broadcast at the live edge. Now the item
/// playing is kept: minimized it is capped to its lowest video quality, and
/// shown again the cap comes off. Only an item loaded as sound alone (the
/// stream was started minimized, or reloaded there) needs its video copy,
/// which is made ready beside it and swapped in once it can play.
enum LiveVideoSwitch: Equatable {
    /// Nothing to do: not live, or nothing loaded.
    case none
    /// Keep the item and cap it to its lowest quality.
    case cap
    /// Keep the item and lift the cap.
    case uncap
    /// The item has no video: prepare one that does, swap when it is ready.
    case swapWhenReady

    static func plan(shown: Bool, isLive: Bool, hasItem: Bool,
                     itemIsSoundOnly: Bool, isPlaying: Bool) -> LiveVideoSwitch {
        guard isLive, hasItem else { return .none }
        if !shown { return .cap }
        guard itemIsSoundOnly else { return .uncap }
        // Paused, the next Play loads the stream fresh, with its video.
        return isPlaying ? .swapWhenReady : .none
    }
}
