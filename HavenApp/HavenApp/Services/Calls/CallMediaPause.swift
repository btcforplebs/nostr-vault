import Foundation
import AVFoundation

/// The app's own players go quiet for a call, and stay out of its audio
/// session until it ends (livestream review M1, 2026-12-02).
///
/// The call takes the session by changing the app's own category, which
/// interrupts nobody: a live stream or song in the mini player, a PiP video
/// or a full-screen video played on into the call, and on hang-up the mini
/// player went on showing "playing" with no sound. The other way round, a
/// video opened during the call took the session for `.playback` and
/// deactivated it, which cut the call's microphone.
///
/// Pausing goes through each player's own pause, so its button, the lock
/// screen and `appAudioIsPlaying` are true when the call ends; nothing
/// starts again on its own. Android twin: CallAudio.kt (audio focus).
@MainActor
enum CallMediaPause {
    static func callBegan() {
        AudioSessionManager.shared.callIsActive = true
        MusicPlayerService.shared.pause()
        PiPManager.shared.pausePlayer()
        if let url = VideoPlayerCache.shared.activeFullScreenURL {
            VideoPlayerCache.shared.storedPlayer(for: url)?.pause()
        }
    }

    /// Safe when no call ran.
    static func callEnded() {
        AudioSessionManager.shared.callIsActive = false
    }
}
