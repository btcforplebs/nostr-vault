import Foundation
import AVFoundation
@preconcurrency import WebRTC

/// The audio session for one call. iOS: voice chat (earpiece for voice,
/// speaker for video, Bluetooth headsets allowed) while the call runs, and
/// whatever was there before (the music player's playback) put back when
/// it ends. The Mac has no audio session: nothing to do.
/// Android twin: CallAudio.kt (D3, MODE_IN_COMMUNICATION).
@MainActor
final class CallAudioSession {
    private var active = false
    #if os(iOS)
    private var previous: (category: AVAudioSession.Category, mode: AVAudioSession.Mode, options: AVAudioSession.CategoryOptions)?
    #endif

    func begin(video: Bool) {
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

    /// Safe to call when no call is running.
    func end() {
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
