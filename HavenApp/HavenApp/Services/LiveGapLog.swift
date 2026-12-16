import AVFoundation
import os

/// Times what a live stream's sound does through a minimize or a reopen, so
/// "no audible gap" is a number, not a feeling (Logen 2026-12-16). For six
/// seconds after the step it samples the player every 20 ms: any sample not
/// playing, muted or at rate 0 counts as silence, and the broadcast clock
/// (`currentDate`) against the wall clock gives the jump. One line in the
/// relay log and the system log: `LiveGap minimize: silent 0 ms (0 stalls),
/// jump +0.02 s, same item yes, variant 658 kbps`.
@MainActor
final class LiveGapLog {
    static let shared = LiveGapLog()
    private static let logger = Logger(subsystem: "com.nostrvault.app", category: "LiveGap")
    private var timer: Timer?

    func watch(_ player: AVPlayer, step: String) {
        timer?.invalidate()
        let startItem = player.currentItem.map(ObjectIdentifier.init)
        let started = Date()
        let startDate = player.currentItem?.currentDate()
        var silentSamples = 0
        var stalls = 0
        var wasSilent = false
        timer = Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                let silent = player.timeControlStatus != .playing || player.isMuted || player.rate == 0
                if silent { silentSamples += 1 }
                if silent && !wasSilent { stalls += 1 }
                wasSilent = silent
                let wall = Date().timeIntervalSince(started)
                guard wall >= 6 else { return }
                timer.invalidate()
                self?.timer = nil
                var jump = "n/a"
                if let startDate, let endDate = player.currentItem?.currentDate() {
                    jump = String(format: "%+.2f s", endDate.timeIntervalSince(startDate) - wall)
                }
                let sameItem = player.currentItem.map(ObjectIdentifier.init) == startItem ? "yes" : "no"
                let kbps = player.currentItem?.accessLog()?.events.last.map { Int($0.indicatedBitrate / 1000) } ?? 0
                let line = "LiveGap \(step): silent \(silentSamples * 20) ms (\(stalls) stalls), jump \(jump), same item \(sameItem), variant \(kbps) kbps"
                Self.logger.notice("\(line, privacy: .public)")
                RelayProcessManager.shared.addLog(line)
            }
        }
    }
}
