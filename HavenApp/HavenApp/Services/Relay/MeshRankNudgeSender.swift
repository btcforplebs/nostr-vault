#if os(macOS)
import Foundation

/// Mac: after a trust rank pass (`RANK_BUILT`), tells each paired device so
/// the ones that copy from this Mac catch up now (MeshRankNudge). Signed by
/// this Mac's mesh key, never the account key. A device that is asleep or
/// off the mesh misses it and catches up at its hourly check; one that does
/// not copy from this Mac answers 404.
@MainActor
final class MeshRankNudgeSender {
    static let shared = MeshRankNudgeSender()

    private var lastSent = 0
    private var sending: Task<Void, Never>?

    func rankBuilt() {
        let now = Int(Date().timeIntervalSince1970)
        guard sending == nil, now - lastSent >= MeshRankNudge.nudgeGap else { return }
        lastSent = now
        let devices = ConfigService.shared.config.meshDevices.map(\.npub)
        guard !devices.isEmpty else { return }
        sending = Task { [weak self] in
            for npub in devices {
                if await MeshCopyNudge.ask(npub) == .asked {
                    RelayProcessManager.shared.addLog("Mesh: told a device about the new trust rank")
                }
            }
            self?.sending = nil
        }
    }
}
#endif
