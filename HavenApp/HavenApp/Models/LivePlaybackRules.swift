import Foundation

/// When the app's players loop, resume and rejoin, for clips against live
/// streams (livestream bug review S5/S7, 2026-12-02). The app treats an
/// `.m3u8` source as live everywhere (FullScreenVideoPlayer.isLive).
enum LivePlaybackRules {
    static func isLive(_ url: URL) -> Bool { url.pathExtension.lowercased() == "m3u8" }

    /// A clip loops; a live stream that reached its end has ended (the host
    /// stopped and the server closed the playlist). Looping it replayed
    /// the last window as if it were still live.
    static func loopsAtEnd(_ url: URL) -> Bool { !isLive(url) }

    /// After a call or Siri, when the system says resume, a full-screen
    /// video plays again if the interruption paused it, or if it still
    /// counts as playing (a short sound can silence it without pausing).
    /// One the user had paused stays paused.
    static func resumesAfterInterruption(pausedByIt: Bool, stillPlaying: Bool, shouldResume: Bool) -> Bool {
        shouldResume && (pausedByIt || stillPlaying)
    }
}
