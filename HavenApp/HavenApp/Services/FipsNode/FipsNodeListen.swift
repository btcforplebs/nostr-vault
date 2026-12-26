#if os(iOS)
import Combine
import Foundation
import UIKit

/// Holds FIPS Node's `listen` on NV's mesh port while this phone serves
/// (FipsNodeListenLogic, devices page flow §5.4 PR 2). iPhone and iPad only:
/// the Mac's FIPS Node does not answer `listen`. haven-go's fd port has no
/// stranger door on this release: anyone but a paired device is closed at
/// accept.
///
/// - Listens when FIPS Node carries the mesh (the fd port is open) and the
///   owner's kiosk runs or the phone shares while open; unlistens when
///   either stops, or on hand back.
/// - Sends `listen` again every 30 s while it wants to listen (a FIPS Node
///   restart clears its listens; a held port just answers `listening`).
/// - An older FIPS Node answers `permission_denied` for port 80: logged once,
///   not asked again until the node restarts or serving starts again. A
///   refusal that can clear (`not_connected`, `out_of_memory`, `addr_in_use`)
///   is asked again on the next look.
@MainActor
final class FipsNodeListen {
    static let shared = FipsNodeListen()

    private var fdPortOpen = false
    private var held: FipsNodeListenLogic.Held = .none
    private var lastUptime: UInt64?
    private var asking = false
    /// A trigger came while a look was under way: look again after it.
    private var pending = false
    /// The last refusal logged, so each one is logged once.
    private var loggedRefusal: String?
    private var timer: Timer?
    private var observers: Set<AnyCancellable> = []

    /// Call once at launch.
    func start() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        for name in [UIApplication.didBecomeActiveNotification, UIApplication.didEnterBackgroundNotification] {
            center.publisher(for: name)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.refresh() }
                .store(in: &observers)
        }
        let mesh = FipsMeshService.shared
        mesh.$kioskActive.combineLatest(mesh.$starting, mesh.$sharingWhileOpen)
            .removeDuplicates { $0 == $1 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &observers)
    }

    /// FipsNodeSwitch opened (hand over, new address) or closed (hand back,
    /// Mesh off) haven-go's fd port.
    func fdPortChanged(open: Bool) {
        fdPortOpen = open
        if !open { lastUptime = nil }
        refresh()
    }

    private func wantsNow() -> Bool {
        let mesh = FipsMeshService.shared
        let ownerKiosk = (mesh.kioskActive || mesh.starting) && !mesh.isTemporaryShare
            && UserDefaults.standard.bool(forKey: FipsMeshService.kioskWantedKey)
        // Under FIPS Node sharing while open never starts the kiosk
        // (shareWhileOpenIfWanted), so ask the same rule it would.
        let own = mesh.ownMeshNpub ?? FipsMeshService.meshNpubFromKey()
        let phones = HomeVaultLogic.phoneTargets(devices: FipsMeshDevices.current(ConfigService.shared.config),
                                                 ownNpub: own, homeVault: nil, mac: nil)
        let whileOpen = HomeVaultLogic.sharesWhileOpen(meshOn: FipsMeshSettings.enabled,
                                                       appActive: UIApplication.shared.applicationState == .active,
                                                       alreadySharing: false, linkedPhones: phones.count)
        return FipsNodeListenLogic.wants(fdPortOpen: fdPortOpen, ownerKiosk: ownerKiosk, sharesWhileOpen: whileOpen)
    }

    /// One look: listen, unlisten or nothing. A trigger that arrives during
    /// a look runs another look when it ends: a stop never waits for the
    /// 30 s timer.
    func refresh() {
        guard !asking else {
            pending = true
            return
        }
        let wants = wantsNow()
        if !wants, held != .listening {
            held = .none // serving starts again later: ask again then
            loggedRefusal = nil
            stopTimer()
            return
        }
        asking = true
        Task { @MainActor in
            let uptime = wants ? FipsNodeListenLogic.uptime(fromStatusReply: await Self.ask(FipsNodeListenLogic.statusRequest)) : nil
            let restarted = FipsNodeListenLogic.restarted(last: lastUptime, now: uptime)
            if uptime != nil { lastUptime = uptime }
            switch FipsNodeListenLogic.step(wants: wants, held: held, restarted: restarted) {
            case .none: break
            case .listen: await listen(restarted: restarted)
            case .unlisten: await unlisten()
            }
            if held == .listening || wants { startTimer() } else { stopTimer() }
            asking = false
            if pending {
                pending = false
                refresh()
            }
        }
    }

    private func listen(restarted: Bool) async {
        let reply = FipsNodeListenLogic.reply(await Self.ask(FipsNodeListenLogic.listenRequest()))
        switch reply {
        case .listening:
            if held != .listening || restarted {
                print("FipsNode: listening on the mesh port")
            }
            held = .listening
            loggedRefusal = nil
        case let .refused(error):
            // Logged once per refusal. One that stands is not asked again
            // until a restart; one that can clear is asked on the next look.
            if loggedRefusal != error { print("FipsNode: listen refused (\(error)); own devices still copy") }
            loggedRefusal = error
            held = FipsNodeListenLogic.refusalStands(error) ? .refused(error) : .none
        case .unlistened, .none:
            // No answer: FIPS Node went away. Ask again on the next look.
            held = .none
        }
    }

    private func unlisten() async {
        _ = await Self.ask(FipsNodeListenLogic.unlistenRequest())
        held = .none
        print("FipsNode: stopped listening on the mesh port")
    }

    private func startTimer() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    /// The bridge read blocks up to 1 s: off the main thread.
    private nonisolated static func ask(_ request: String) async -> Data? {
        await Task.detached(priority: .utility) { try? FipsNodeBridgeClient.ask(Data(request.utf8)) }.value
    }
}
#endif
