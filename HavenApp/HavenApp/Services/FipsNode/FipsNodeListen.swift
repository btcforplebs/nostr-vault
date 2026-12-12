#if os(iOS)
import Combine
import Foundation
import UIKit

/// Holds FIPS Node's `listen` on NV's mesh port while this phone serves, and
/// opens haven-go's fd door for strangers with it (FipsNodeListenLogic,
/// devices page flow §5.4 PR 2). iPhone and iPad only: the Mac's FIPS Node
/// does not answer `listen`, and the Mac keeps NV's engine as its strangers'
/// door.
///
/// - Listens when FIPS Node carries the mesh (the fd port is open) and the
///   owner's kiosk runs or the phone shares while open; unlistens and shuts
///   the door when either stops, or on hand back.
/// - Listens again when FIPS Node's `uptime_s` falls (a restart clears its
///   listens), checked every 30 s while it wants to listen.
/// - An older FIPS Node answers `permission_denied` for port 80: logged once,
///   not asked again until the node restarts or serving starts again.
/// - Strangers' bytes at the door count against the kiosk's daily budget.
@MainActor
final class FipsNodeListen {
    static let shared = FipsNodeListen()

    private var fdPortOpen = false
    private var held: FipsNodeListenLogic.Held = .none
    private var lastUptime: UInt64?
    private var lastMoved: Int64 = 0
    private var doorOpen = false
    private var asking = false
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

    /// One look: listen, unlisten or nothing. A look already under way
    /// covers any trigger that arrives during it.
    func refresh() {
        guard !asking else { return }
        let wants = wantsNow()
        if !wants, held != .listening {
            held = .none // serving starts again later: ask again then
            stopTimer()
            return
        }
        asking = true
        Task { @MainActor in
            defer { asking = false }
            let uptime = wants ? FipsNodeListenLogic.uptime(fromStatusReply: await Self.ask(FipsNodeProbeLogic.statusRequest)) : nil
            let restarted = FipsNodeListenLogic.restarted(last: lastUptime, now: uptime)
            if uptime != nil { lastUptime = uptime }
            switch FipsNodeListenLogic.step(wants: wants, held: held, restarted: restarted) {
            case .none: break
            case .listen: await listen(restarted: restarted)
            case .unlisten: await unlisten()
            }
            chargeDoor()
            if held == .listening || wants { startTimer() } else { stopTimer() }
        }
    }

    private func listen(restarted: Bool) async {
        let reply = FipsNodeListenLogic.reply(await Self.ask(FipsNodeListenLogic.listenRequest()))
        switch reply {
        case .listening:
            if held != .listening || restarted {
                print("FipsNode: listening on the mesh port, strangers reach the mesh door while this phone serves")
            }
            held = .listening
            openDoor()
        case let .refused(error):
            // Logged once per refusal; not asked again until a restart.
            if held != .refused(error) { print("FipsNode: listen refused (\(error)); own devices still copy, strangers don't reach this phone") }
            held = .refused(error)
            shutDoor()
        case .unlistened, .none:
            // No answer: FIPS Node went away. The probe hands back; ask again
            // on the next look.
            held = .none
            shutDoor()
        }
    }

    private func unlisten() async {
        shutDoor()
        _ = await Self.ask(FipsNodeListenLogic.unlistenRequest())
        held = .none
        print("FipsNode: stopped listening on the mesh port")
    }

    /// Opens the door once per serving session (a re-listen after a FIPS
    /// Node restart keeps it): haven-go counts the session from zero.
    private func openDoor() {
        guard !doorOpen else { return }
        let mesh = FipsMeshService.shared
        mesh.budget.roll(to: Date())
        lastMoved = 0
        doorOpen = true
        SetMeshFdStrangersC(mesh.budget.sessionLimit)
    }

    private func shutDoor() {
        guard doorOpen else { return }
        chargeDoor()
        SetMeshFdStrangersC(0)
        doorOpen = false
        lastMoved = 0
    }

    /// Adds what strangers moved at the door since the last charge to the
    /// kiosk's daily budget.
    private func chargeDoor() {
        guard doorOpen else { return }
        let moved = Int64(MeshFdStrangersMovedC())
        let new = FipsNodeListenLogic.newBytes(moved: moved, last: lastMoved)
        lastMoved = moved
        guard new > 0 else { return }
        let mesh = FipsMeshService.shared
        mesh.budget.add(new, now: Date())
        mesh.saveBudget()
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
        await Task.detached(priority: .utility) { FipsNodeProbe.bridgeAsk(request) }.value
    }
}
#endif
