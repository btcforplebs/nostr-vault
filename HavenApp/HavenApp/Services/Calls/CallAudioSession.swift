import Foundation
import AVFoundation
@preconcurrency import WebRTC

/// The audio session for one call. iOS: voice chat (earpiece for voice,
/// speaker for video, Bluetooth headsets allowed) while the call runs, and
/// whatever was there before (the music player's playback) put back when
/// it ends. The Mac has no audio session: nothing to do.
///
/// The work runs on its own serial queue, never the main thread:
/// `setActive` waits on the audio server and can take a long time (on a
/// simulator it hung for good and froze the call screen before any answer
/// went out, 2026-12-01). The call's signaling and timers go on meanwhile.
/// Android twin: CallAudio.kt (D3, MODE_IN_COMMUNICATION).
final class CallAudioSession: @unchecked Sendable {
    private let queue = DispatchQueue(label: "nv.calls.audio-session")
    private var active = false
    #if os(iOS)
    private var previous: (category: AVAudioSession.Category, mode: AVAudioSession.Mode, options: AVAudioSession.CategoryOptions)?
    #endif

    func begin(video: Bool) {
        queue.async { [self] in
            guard !active else { return }
            active = true
            #if os(iOS)
            let system = AVAudioSession.sharedInstance()
            previous = (system.category, system.mode, system.categoryOptions)
            let rtc = RTCAudioSession.sharedInstance()
            rtc.lockForConfiguration()
            defer { rtc.unlockForConfiguration() }
            var options: AVAudioSession.CategoryOptions = [.allowBluetooth, .allowBluetoothA2DP]
            if video { options.insert(.defaultToSpeaker) }
            try? rtc.setCategory(.playAndRecord, mode: video ? .videoChat : .voiceChat, options: options)
            try? rtc.setActive(true)
            #endif
        }
    }

    /// Safe to call when no call is running.
    func end() {
        queue.async { [self] in
            guard active else { return }
            active = false
            #if os(iOS)
            let rtc = RTCAudioSession.sharedInstance()
            rtc.lockForConfiguration()
            defer { rtc.unlockForConfiguration() }
            try? rtc.setActive(false)
            if let previous {
                try? rtc.setCategory(previous.category, mode: previous.mode, options: previous.options)
            }
            previous = nil
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            #endif
        }
    }
}
