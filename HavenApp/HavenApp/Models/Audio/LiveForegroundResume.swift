import Foundation

/// Coming back to the app, a live stream another app's sound paused carries
/// on only while that other sound has stopped. Over Spotify (or any app)
/// still playing it stays paused (Logen 2026-12-04, L13): the owner can press
/// play. Android twin: `LiveForegroundResume` (OtherAppAudio.kt).
enum LiveForegroundResume {
    /// - Parameters:
    ///   - pausedByInterruption: another app took the sound from our playing stream.
    ///   - isLive: the current item is a live stream (songs never resume).
    ///   - isPlaying: ours is already playing.
    ///   - otherAudioPlaying: another app is playing sound right now.
    static func shouldPlay(pausedByInterruption: Bool, isLive: Bool, isPlaying: Bool,
                           otherAudioPlaying: Bool) -> Bool {
        pausedByInterruption && isLive && !isPlaying && !otherAudioPlaying
    }
}
