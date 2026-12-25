import AVFoundation
import Foundation

/// The player's audio session and what an interruption or a return to the
/// app does to playback: the interruption glue (L7), the foreground resume
/// (L13) and the end of a track or stream (L12). Moved out of
/// MusicPlayerService.swift, which was past 800 lines.
extension MusicPlayerService {
    /// Coming back to the app: a live stream that was playing until another
    /// app took the sound plays again, unless that app is still playing (L13).
    /// Songs, and anything the owner paused, stay paused.
    func resumeAfterReturning() {
        #if os(iOS)
        let otherAudioPlaying = AVAudioSession.sharedInstance().isOtherAudioPlaying
        #else
        let otherAudioPlaying = false
        #endif
        guard LiveForegroundResume.shouldPlay(
            pausedByInterruption: pausedByInterruption, isLive: current?.isLive == true,
            isPlaying: isPlaying, otherAudioPlaying: otherAudioPlaying) else { return }
        resume()
    }

    func trackEnded() {
        // A minimized clip plays once: left to loop, it would run on with
        // the screen off.
        // A stream that ended (its host stopped) leaves too (L12).
        if let track = current,
           MiniPlayerEnd.shouldClear(isVideo: track.isVideo, isLive: track.isLive, ended: true, failed: false) { return stop() }
        if let track = current {
            AudioResumeStore.shared.finish(track)
            ValueStreamService.shared.ended(track)
        }
        if repeatMode == .one, current?.isLive != true, AudioPlaybackRules.repeats(current?.source) {
            seek(to: 0)
            resume()
        } else if hasNext {
            next()
        } else {
            isPlaying = false
            seek(to: 0)
            handSessionBack()
        }
    }

    /// The queue is done: other apps get the sound back (review L9),
    /// unless a full-screen video or PiP holds it now.
    func handSessionBack() {
        guard VideoPlayerCache.shared.activeFullScreenURL == nil else { return }
        AudioSessionManager.shared.enableMixingWithOthers()
    }

    // MARK: - Audio session

    /// The app runs `.ambient` so muted feed videos never stop your music
    /// from other apps. Music needs `.playback`, which is what keeps it
    /// going in the background and with the ring/silent switch on.
    func activateSession() {
        // A live voice session owns the audio session until it ends.
        if AudioSessionManager.shared.callIsActive { return }
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        // Already .playback (a stream window's .moviePlayback, adopted on
        // Minimize): changing the mode on a live session reroutes the
        // sound and can click. Only an .ambient session needs switching.
        if session.category != .playback {
            try? session.setCategory(.playback, mode: .default, options: [])
        }
        try? session.setActive(true)
        #endif
    }

    func deactivateSession() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        try? session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
        #endif
    }

    #if os(iOS)
    func handleInterruption(_ note: Notification) {
        guard let info = note.userInfo,
              let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            if interruption.began() {
                isPlaying = false
                pausedByInterruption = current?.isLive == true
                updateNowPlaying()
            }
        case .ended:
            let options = AVAudioSession.InterruptionOptions(
                rawValue: info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            // Only what the interruption itself stopped: a stream the live
            // window paused stays paused, or it plays over the window's video.
            if interruption.ended(shouldResume: options.contains(.shouldResume)), current != nil { resume() }
        @unknown default:
            break
        }
    }
    #endif
}
