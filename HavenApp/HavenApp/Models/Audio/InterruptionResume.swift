import Foundation

/// Whether an audio interruption (a call, Siri, another app) stopped our
/// song or stream, so its end may resume it (L7). The player's own watcher
/// can see the pause first and clear "playing" before the interruption's
/// .began arrives; read then, a playing song looked paused and never came
/// back. A pause the watcher saw within `grace` of .began counts as the
/// interruption's. One seen earlier (headphones unplugged, the stream
/// window's own pause) or made here (`ownerStopped`) does not.
struct InterruptionResume {
    static let grace: TimeInterval = 1

    private var playing = false
    private var watcherPausedAt: Date?
    private var interrupted = false

    /// Our playing state changed (any path).
    mutating func setPlaying(_ on: Bool) {
        playing = on
        if on { watcherPausedAt = nil }
    }

    /// The player stopped on its own (not through `pause()` here).
    mutating func watcherSawPause(at now: Date = Date()) {
        watcherPausedAt = now
    }

    /// The owner paused or the app stopped: nothing to resume.
    mutating func ownerStopped() {
        playing = false
        watcherPausedAt = nil
        interrupted = false
    }

    /// The interruption began: true when it stopped something playing.
    mutating func began(at now: Date = Date()) -> Bool {
        let justPaused = watcherPausedAt.map { now.timeIntervalSince($0) <= Self.grace } ?? false
        interrupted = playing || justPaused
        return interrupted
    }

    /// The interruption ended: true when what it stopped plays again.
    mutating func ended(shouldResume: Bool) -> Bool {
        defer { interrupted = false }
        return interrupted && shouldResume
    }
}
