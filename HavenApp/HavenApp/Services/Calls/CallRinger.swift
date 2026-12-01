import Foundation
import AVFoundation
import UserNotifications
#if os(iOS)
import AudioToolbox
#endif

/// Rings for an incoming call while the app is open: a looping chime and,
/// on iPhone, a buzz every two seconds. In the background it posts one
/// notification instead. (Lock-screen ringing needs CallKit + PushKit: A5,
/// Logen's call.) Android twin: CallRinger.kt.
@MainActor
final class CallRinger: CallRinging {
    static let shared = CallRinger()

    private var player: AVAudioPlayer?
    private var buzz: Task<Void, Never>?
    private static let notificationId = "nv-call-incoming"

    func startRinging(_ session: CallSession) {
        stopRinging()
        if let url = Bundle.main.url(forResource: "Juntos", withExtension: "mp3"),
           let player = try? AVAudioPlayer(contentsOf: url) {
            player.numberOfLoops = -1
            player.play()
            self.player = player
        }
        #if os(iOS)
        buzz = Task { @MainActor in
            while !Task.isCancelled {
                AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
        #endif
        if !LocalNotificationService.shared.appInForeground { notify(session) }
    }

    func stopRinging() {
        player?.stop()
        player = nil
        buzz?.cancel()
        buzz = nil
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.notificationId])
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [Self.notificationId])
    }

    private func notify(_ session: CallSession) {
        let content = UNMutableNotificationContent()
        let name = NostrService.shared.profiles[session.peer]?.shownName ?? String(session.peer.prefix(8))
        content.title = name
        content.body = CallText.kind(session.type)
        content.sound = .default
        let request = UNNotificationRequest(identifier: Self.notificationId, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
