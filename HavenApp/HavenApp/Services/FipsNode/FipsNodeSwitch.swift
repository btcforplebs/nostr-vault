import Combine
import Foundation

/// Moves this device's mesh traffic onto the FIPS Node app when it runs, and
/// back onto NV's engine when it stops (plan P4,
/// RESEARCH/NV_NEXT_VERSION_WITH_FIPS_NODE §5). The decisions are
/// FipsNodeSwitchLogic; this applies them to the app.
///
/// DARK on this release: it followed FipsNodeProbe, which took the node's
/// npub and address from an unauthenticated loopback reply, and reached paired
/// devices at their FIPS Node binding. Both are gone, so nothing calls
/// `settled` and the route stays on the engine. It turns on again only with a
/// trusted source for FIPS Node's state.
///
/// While FIPS Node runs: reads of other vaults go to their fd address
/// (`ingressBase`), haven-go listens on this device's fd /128
/// (SetMeshFdListenC: paired devices get the relay, everyone else is
/// closed), Nearby is off (FIPS Node has its own
/// links), and on iOS NV's engine is stopped, kiosk mode too (FIPS way
/// only; FIPS Node's fd door takes strangers). The Mac keeps its engine: it is the strangers' door
/// (Logen's decision 3).
@MainActor
final class FipsNodeSwitch: FipsNodeSwitchEffects {
    static let shared = FipsNodeSwitch()

    private lazy var switcher = FipsNodeSwitcher(effects: self)
    private var idleTimer: Timer?

    /// Call once at launch. Dark: no source feeds `settled` (see above).
    func start() {}

    /// Builds with FIPS Node bindings kept the paired devices' checked
    /// bindings and this device's own in UserDefaults. Nothing reads them
    /// now: removed at launch so no kept binding survives the update.
    nonisolated static func forgetOldBindings() {
        UserDefaults.standard.removeObject(forKey: "fipsNodeBindings.v1")
        UserDefaults.standard.removeObject(forKey: "fipsNodeOwnBinding.v1")
    }

    /// The last step logged, so a wait is logged once, not on every retry.
    private var lastLogged: FipsNodeSwitchLogic.Step = .none

    private func settled(_ state: FipsNodeState) {
        let step = switcher.settled(state)
        log(step)
        followWaiting()
    }

    /// While a copy holds the switch, ask again every 5 s until it ends.
    private func followWaiting() {
        guard switcher.waiting != nil else {
            idleTimer?.invalidate()
            idleTimer = nil
            // The wait is over: the next one is logged again.
            if lastLogged == .waitForIdle { lastLogged = .none }
            return
        }
        guard idleTimer == nil else { return }
        idleTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let step = self.switcher.retryIfWaiting() { self.log(step) }
                self.followWaiting()
            }
        }
    }

    private func log(_ step: FipsNodeSwitchLogic.Step) {
        // print reaches relay.log, the file pulled off a device. No addresses.
        if step == .waitForIdle, lastLogged == .waitForIdle { return }
        if step != .none { lastLogged = step }
        switch step {
        case .none: break
        case .waitForIdle: print("FipsNode: running, switching once the copy in progress ends")
        case .handOver: print("FipsNode: running, mesh traffic now goes through FIPS Node")
        case .readdress: print("FipsNode: new address, fd listener moved")
        case .handBack: print("FipsNode: stopped, back on Nostr Vault's own mesh engine")
        }
    }

    // MARK: Ingress

    /// The base that reaches `meshNpub`'s vault through FIPS Node, or nil
    /// while the engine is the path. Every vault is reached
    /// at their mesh key (no FIPS Node bindings on this release).
    nonisolated static func ingressBase(meshNpub: String) -> URL? {
        guard FipsNodePath.isActive else { return nil }
        let bound: [String: String] = [:]
        #if os(iOS)
        return FipsNodeRouteLogic.ingressBase(meshNpub: meshNpub, boundNodes: bound, useDNS: true)
        #else
        return FipsNodeRouteLogic.ingressBase(meshNpub: meshNpub, boundNodes: bound, useDNS: false)
        #endif
    }

    // MARK: FipsNodeSwitchEffects

    func busy() -> Bool {
        let copy = MeshCopyV2Service.shared
        if copy.progress != nil || copy.starting { return true }
        return macSyncBusy()
    }

    func macSyncBusy() -> Bool {
        #if os(iOS)
        return RelayConfiguration.macSyncNeedsMesh(
            mesh: RelayConfiguration.macMeshRelay,
            status: RelayConfiguration.macSyncStatus(under: ConfigService.shared.relayDataDir),
            now: Date())
        #else
        return false
        #endif
    }

    func copyMark() -> String? {
        let copy = MeshCopyV2Service.shared
        guard copy.isCopyActive else { return nil }
        guard let p = copy.progress else { return "starting" }
        return "\(p.stage) \(p.part) \(p.bytes.done) \(p.items.done)"
    }

    func cancelCopy() {
        print("FipsNode: the copy in progress made no progress for \(Int(FipsNodeSwitcher.stallAfter)) s, cancelled so mesh traffic moves to FIPS Node")
        MeshCopyV2Service.shared.cancel()
    }

    func meshOn() -> Bool {
        #if os(iOS)
        FipsMeshSettings.enabled
        #else
        MacFipsMeshService.shared.enabled
        #endif
    }

    /// The Mesh switch moved (FipsMeshService / MacFipsMeshService).
    func meshSwitchChanged() {
        switcher.meshSwitchChanged()
    }

    func stopEngine() {
        #if os(iOS)
        FipsMeshService.shared.fipsNodeTookOver()
        #endif
    }

    func resumeEngine() {
        #if os(iOS)
        FipsMeshService.shared.fipsNodeLeft()
        #endif
    }

    func listenFd(address: String?) {
        let rc = (address ?? "").withCString {
            SetMeshFdListenC(UnsafeMutablePointer(mutating: $0), Int32(address == nil ? 0 : FipsNodeRouteLogic.meshPort))
        }
        if rc != 0 { print("FipsNode: fd listener refused the address (\(rc))") }
        #if os(iOS)
        FipsNodeListen.shared.fdPortChanged(open: address != nil && rc == 0)
        #endif
    }

    func restartRelay() {
        // Only when the relay dials another vault over the mesh: the fd
        // listener itself opens and closes without a restart.
        #if os(iOS)
        // Not dialed the Mac yet (at launch, or no answer so far): no
        // restart, dial on the new path and restart only if one answers.
        guard RelayConfiguration.macMeshRelay != nil else {
            RelayProcessManager.shared.redialMeshVaultsOnNewPath()
            return
        }
        #else
        guard RelayConfiguration.macMeshRelay != nil else { return }
        #endif
        Task { _ = await RelayProcessManager.shared.gracefulRestart() }
    }
}
