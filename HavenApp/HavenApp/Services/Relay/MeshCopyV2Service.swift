import Foundation
import Combine
import Network
#if os(iOS)
import UIKit
#endif

/// B's side of the mesh vault copy v2 (docs/MESH_COPY_V2_CONTRACT.md). The
/// engine does the transfer, the restore and the relays; this signs the one
/// start, dials the other device, and reads the `COPY` lines. It also resumes
/// a cut copy and runs the catch-up when the relay starts or the app comes
/// back, for devices copied from before. Android's twin is `MeshCopyV2.kt`.
@MainActor
final class MeshCopyV2Service: ObservableObject {
    static let shared = MeshCopyV2Service()

    /// The latest `COPY` line of the copy this app started (nil before one).
    @Published private(set) var progress: MeshCopyV2.Progress?
    /// The other device's name for the screen, while a copy is on.
    @Published private(set) var peerName = ""
    /// The start is being made (dialling, signing, waiting for the relay).
    @Published private(set) var starting = false
    /// The other device can't be reached: `.after` while B keeps trying,
    /// `.gaveUp` once it has tried for a few minutes (then `tryAgain`).
    @Published private(set) var unreachable: MeshCopyV2.Retry = .none
    /// Each copied-from device's catch-up, as Settings › Your Devices shows
    /// it (MeshSyncStatusRow). Android: MeshCopyStarter.sync.
    @Published private(set) var syncState = MeshSyncState()

    private static let recordKey = "meshCopyV2.record"
    private var record: MeshCopyV2.Record {
        didSet {
            guard record != oldValue else { return }
            save()
            syncState.lastAt = record.copied
            syncState.caughtUp = record.caughtUp ?? [:]
        }
    }
    /// The peer the running copy (or catch-up) is with.
    private var current: String? {
        didSet {
            // When this app started the run now under way (G1 stamp).
            if current != oldValue { currentStartedAt = current == nil ? nil : Self.now }
            syncState.running = current
            #if os(iOS)
            holdBackgroundTime(current != nil)
            #endif
        }
    }
    #if os(iOS)
    /// Background time while a copy or catch-up runs (MeshCopyV2Service+Background).
    var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    #endif
    /// When the run with `current` started, as this app saw it.
    private var currentStartedAt: Int?
    /// Sync now's queue is being worked through (it awaits the dial).
    private var draining = false
    private var watchers: Set<AnyCancellable> = []
    /// The next try at an unreachable copy, while one is waiting.
    private var retryTask: Task<Void, Never>?
    /// Stops in a row the pending copy starts again from (`againAfter`).
    private var restarts = 0
    /// When the pending copy was last tried, and whether the mesh reached its device.
    private var triedAt = 0
    private var reached = false
    /// The look for due devices while the app is open (MeshCopyV2.lookEvery).
    private var recheckTask: Task<Void, Never>?
    /// When each device's catch-up was last tried, and the last full check.
    private var syncTriedAt: [String: Int] = [:]
    private var checkedAt = 0
    /// When each paired desktop this device never copied from last had a
    /// rank pull started, this run (MeshRankPull.due).
    private var rankPulledAt: [String: Int] = [:]

    private static var now: Int { Int(Date().timeIntervalSince1970) }

    /// Whether this device is on Wi-Fi (or a wire) now, for Wi-Fi only.
    private let path = NWPathMonitor()
    private var onWiFi = false

    /// A copy or catch-up is starting or running. A relay restart would cut
    /// it, so settings restarts wait for this to clear
    /// (`MeshCopyV2.settingsRestartWait`).
    var isCopyActive: Bool { starting || current != nil }

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.recordKey),
           let r = try? JSONDecoder().decode(MeshCopyV2.Record.self, from: data) {
            record = r
        } else {
            record = MeshCopyV2.Record()
        }
        syncState.lastAt = record.copied
        syncState.caughtUp = record.caughtUp ?? [:]
    }

    private func save() {
        if let data = try? JSONEncoder().encode(record) { UserDefaults.standard.set(data, forKey: Self.recordKey) }
    }

    /// Resume and catch up when the relay comes up and when the app comes back.
    func startWatching() {
        guard watchers.isEmpty else { return }
        path.pathUpdateHandler = { [weak self] p in
            let wifi = p.status == .satisfied && (p.usesInterfaceType(.wifi) || p.usesInterfaceType(.wiredEthernet))
            Task { @MainActor in self?.onWiFi = wifi }
        }
        path.start(queue: DispatchQueue(label: "com.haven.mesh-copy.path"))
        RelayProcessManager.shared.$isRunning
            .removeDuplicates()
            .sink { [weak self] running in
                // A stopped relay ends its copy run (the engine keeps the
                // state); the next start resumes it.
                if running { self?.reconnect() } else { self?.current = nil }
            }
            .store(in: &watchers)
        #if os(iOS)
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.reconnect() }
            .store(in: &watchers)
        #endif
        #if os(iOS)
        let link = FipsMeshService.shared.$status.map { _ in () }
        #else
        let link = MacFipsMeshService.shared.$status.map { _ in () }
        #endif
        // After the new value is in: $status fires before it.
        link.receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.linkChanged() }
            .store(in: &watchers)
        CopySettingsSync.shared.startWatching()
        CopyAccountsSync.shared.startWatching()
        // Every 15 minutes with each device copied from (`look`). A Mac's new
        // trust rank arrives on its nudge; a missed one comes within the hour.
        recheckTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(MeshCopyV2.lookEvery) * 1_000_000_000)
                self?.look()
            }
        }
    }

    /// A device this one copies from has a new trust rank (`RANK_READY`):
    /// catch up with it now, due or not. While another copy runs it stays
    /// queued for that one's end.
    func rankReady(_ peers: [String]) {
        guard RelayProcessManager.shared.isRunning else { return }
        adoptHeldPeers()
        // A paired desktop never copied from gets a rank pull instead (MeshRankPull).
        let rankOnly = MeshRankPull.peers(Self.pairedDevices, copied: record.copied, pending: record.pending?.peer)
        let known = peers.filter { (record.copied[$0] != nil || rankOnly.contains($0)) && record.pending?.peer != $0 }
        guard !known.isEmpty else { return }
        syncState.queued = MeshSyncStatus.queued(syncState.queued, adding: known, running: current)
        Task { await syncQueued() }
    }

    /// Devices the engine copied from that the record lost come back
    /// (Record.adopt).
    private func adoptHeldPeers() {
        guard let raw = CopyHeldPeersC() else { return }
        defer { free(raw) }
        guard let data = String(cString: raw).data(using: .utf8),
              let held = try? JSONDecoder().decode([String].self, from: data) else { return }
        record.adopt(held)
    }

    /// A first copy stopped on a refused token starts again (Record.restartRefused).
    private func restartRefusedCopy() -> Bool {
        guard let raw = CopyRefusedPeersC() else { return false }
        defer { free(raw) }
        guard let data = String(cString: raw).data(using: .utf8),
              let refused = try? JSONDecoder().decode([String].self, from: data) else { return false }
        #if os(iOS)
        let names = Dictionary(FipsMeshDevices.current(ConfigService.shared.config).map { ($0.npub, $0.displayName) },
                               uniquingKeysWith: { first, _ in first })
        #else
        // My Devices is iOS-only; names only fill in peerName for display.
        let names: [String: String] = [:]
        #endif
        record.restartRefused(refused, names: names)
        guard let p = record.pending else { return false }
        peerName = p.name
        Task { await run(peer: p.peer, fresh: true) }
        return true
    }

    // MARK: Start

    /// Copies this vault from the linked device `peer` (its mesh npub).
    /// Called on any link where this device is B. A second call for the
    /// same peer while one is on does nothing.
    @discardableResult
    func start(peer: String, name: String) async -> MeshCopyV2.StartResult {
        if current == peer || (starting && record.pending?.peer == peer) {
            Self.log(.alreadyRunning, peer: peer)
            return .busy
        }
        record.pending = .init(peer: peer, name: name, freshStart: true)
        restarts = 0
        record.retryNow()
        stopRetrying()
        peerName = name
        progress = nil
        return await run(peer: peer, fresh: true)
    }

    /// The failed state's Try again: a fresh few minutes of tries.
    func tryAgain() {
        guard let p = record.pending, !starting, current == nil else { return }
        restarts = 0
        record.retryNow()
        stopRetrying()
        peerName = p.name
        Task { await run(peer: p.peer, fresh: p.freshStart) }
    }

    func cancel() {
        stopRetrying()
        _ = CancelCopyC()
    }

    private func stopRetrying() {
        retryTask?.cancel()
        retryTask = nil
        unreachable = .none
    }

    /// The pending copy with `peer` missed its device: try again shortly,
    /// or, after `unreachableRetryFor`, show it failed.
    private func missed(peer: String) {
        record.missed(peer: peer, now: Self.now)
        let next = record.retry(now: Self.now)
        retryTask?.cancel()
        retryTask = nil
        unreachable = next
        guard case .after(let seconds) = next else { return }
        tryPending(peer: peer, in: seconds)
    }

    /// One more try at the pending copy with `peer`, `seconds` from now.
    private func tryPending(peer: String, in seconds: Int) {
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.retryTask = nil
            guard let p = self.record.pending, p.peer == peer, !self.starting, self.current == nil else { return }
            await self.run(peer: p.peer, fresh: p.freshStart)
        }
    }

    /// The mesh reaches the pending copy's device again: carry on now, not
    /// at the next try. Once per time it comes back, 15 s apart at least.
    private func linkChanged() {
        guard let p = record.pending else { reached = false; return }
        #if os(iOS)
        let now = FipsMeshService.shared.reachedNpubs.contains(p.peer)
        #else
        let now = MacFipsMeshService.shared.reachedNpubs.contains(p.peer)
        #endif
        defer { reached = now }
        guard now, !reached, unreachable != .none, !starting, current == nil,
              RelayProcessManager.shared.isRunning,
              Self.now - triedAt >= MeshCopyV2.unreachableRetryEvery else { return }
        record.retryNow()
        stopRetrying()
        Task { await run(peer: p.peer, fresh: p.freshStart) }
    }

    /// Remove device, both sides (any device can be A or B; Tron's review of
    /// #1788/#1790). As A: the engine drops that device's copy tokens and the
    /// copies they could read, on disk too. As B: a running copy with it is
    /// stopped, and it is never resumed or caught up with again.
    func forget(peer: String) {
        let revoked = peer.withCString { RevokeCopyTokensC(mutating($0)) }
        if revoked == 0 { RelayProcessManager.shared.addLog("Mesh copy: a removed device's copy access was revoked") }
        if current == peer { cancel() }
        if record.pending?.peer == peer { stopRetrying() }
        record.forget(peer)
        syncState.queued.removeAll { $0 == peer }
        syncState.failed[peer] = nil
    }

    /// Once a minute while the app is open: starts what is due. A first copy
    /// B gave up on gets one try per `syncEvery`, and doesn't hold up the
    /// catch-ups with the other devices.
    private func look() {
        #if os(iOS)
        guard UIApplication.shared.applicationState != .background else { return }
        #endif
        guard !starting, current == nil, retryTask == nil, RelayProcessManager.shared.isRunning else { return }
        let now = Self.now
        if let p = record.pending, now - triedAt >= MeshCopyV2.syncEvery {
            peerName = p.name
            Task { await run(peer: p.peer, fresh: p.freshStart) }
            return
        }
        if record.pending == nil, now - checkedAt >= Int(MeshRankNudge.recheckEvery) { return reconnect() }
        syncState.queued = MeshSyncStatus.queued(syncState.queued, adding: record.lookDue(now: now, tried: syncTriedAt),
                                                 running: nil)
        if !syncState.queued.isEmpty { Task { await syncQueued() } }
    }

    /// The pending copy resumes; copied devices get a catch-up when due.
    private func reconnect() {
        guard !starting, current == nil, RelayProcessManager.shared.isRunning else { return }
        checkedAt = Self.now
        if let p = record.pending {
            // The relay came up or the app came back: a fresh window of tries.
            record.retryNow()
            stopRetrying()
            peerName = p.name
            Task { await run(peer: p.peer, fresh: p.freshStart) }
            return
        }
        if !syncState.queued.isEmpty {
            Task { await syncQueued() }
            return
        }
        adoptHeldPeers()
        if restartRefusedCopy() { return }
        // Every device due, one after another: one that is away must not
        // keep the others waiting. Rank only: every paired desktop never
        // copied from, hourly.
        let due = record.syncDue(now: Self.now) + MeshRankPull.due(
            Self.pairedDevices, copied: record.copied, pending: record.pending?.peer, pulledAt: rankPulledAt, now: Self.now)
        guard !due.isEmpty else { return }
        syncState.queued = MeshSyncStatus.queued(syncState.queued, adding: due, running: current)
        Task { await syncQueued() }
    }

    /// My Devices, for the rank pull (a Mac ranks for itself: none there).
    private static var pairedDevices: [MeshDevice] {
        #if os(iOS)
        return FipsMeshDevices.current(ConfigService.shared.config)
        #else
        return []
        #endif
    }

    /// Hands one rank pull to the engine (RankPullC), with a fresh start
    /// signed by this device's mesh key for when it holds no token.
    private func rankPull(peer: String, base: String) -> MeshCopyV2.StartResult {
        guard let url = URL(string: base), let tags = MeshRankPull.startTags(base: url, receiver: peer),
              let auth = MeshKeySigner.authorization(kind: 27235, content: "", tags: tags) else {
            Self.log(.notSigned("no rank start"), peer: peer)
            return .failed(-1)
        }
        let result = MeshCopyV2.StartResult(code: peer.withCString { p in base.withCString { b in
            auth.withCString { a in RankPullC(mutating(p), mutating(b), mutating(a)) }
        } })
        if result == .started { rankPulledAt[peer] = Self.now }
        return result
    }

    /// A rank pull ended (`RANK_PULLED`): its failure kept for My Web's
    /// Desktop Vault, a new rank read now, then the next queued device.
    func rankPulled(_ lines: [MeshRankPull.Pulled]) {
        for line in lines {
            if MeshRankPull.cutShort(line.error) { rankPulledAt[line.peer] = nil }
            syncState.failed[line.peer] = line.error.isEmpty ? nil : line.error
            #if os(iOS)
            if line.got > 0 { DiscoveryReachStore.shared.refresh() }
            #endif
            if current == line.peer { current = nil }
        }
        if !syncState.queued.isEmpty { Task { await syncQueued() } }
    }

    /// Hands one catch-up to the engine. No signed start: the engine holds
    /// the copy token, and the mesh never uses the account key.
    private func catchUp(peer: String, base: String) -> MeshCopyV2.StartResult {
        // A light phone (Full copy off), or a full one off Wi-Fi while Wi-Fi
        // only is on, catches up on notes only (multi-Mac rules §3, rule 7).
        let filesToo = catchUpMovesFiles
        return MeshCopyV2.StartResult(code: peer.withCString { p in base.withCString { b in
            filesToo ? CopySyncC(mutating(p), mutating(b)) : CopySyncNotesOnlyC(mutating(p), mutating(b))
        } })
    }

    // MARK: Sync now

    /// Settings › Your Devices › Sync now: a catch-up with every device this
    /// one copied from, the longest ago first, one after another (the engine
    /// runs one at a time), due or not. Not before setup, and not with the
    /// device a copy is still pending with (that copy resumes on its own).
    /// Twin of Android's MeshCopyStarter.syncNow (D1).
    func syncNow() {
        guard ConfigService.shared.config.hasCompletedSetup else { return }
        let peers = MeshSyncStatus.syncNowOrder(copied: record.copied, pending: record.pending?.peer, running: current)
        guard !peers.isEmpty else { return }
        syncState.queued = MeshSyncStatus.queued(syncState.queued, adding: peers, running: current)
        Task { await syncQueued() }
    }

    /// A catch-up with each of `peers` now, due or not (the Cashu new-wallet
    /// gate, G1). Only devices copied from before; one already running is
    /// left alone (its stamp starts before the ask, so the caller asks again
    /// once it ends). Returns the peers it could queue.
    @discardableResult
    func catchUpNow(_ peers: [String]) -> [String] {
        guard RelayProcessManager.shared.isRunning else { return [] }
        let ok = peers.filter { record.copied[$0] != nil && record.pending?.peer != $0 && current != $0 }
        guard !ok.isEmpty else { return [] }
        syncState.queued = MeshSyncStatus.queued(syncState.queued, adding: ok, running: current)
        Task { await syncQueued() }
        return ok
    }

    /// Starts the next queued catch-up, unless one is running (its end comes
    /// back here through `handle`). A device that can't be dialled or that
    /// the engine refuses is marked and skipped; a busy engine or a stopped
    /// relay keeps the queue for the next end or start.
    private func syncQueued() async {
        guard !draining else { return }
        draining = true
        defer { draining = false }
        while current == nil, !starting, let peer = syncState.queued.first {
            guard RelayProcessManager.shared.isRunning else { return }
            let base = await Self.base(peer)
            // Removed, or started by someone else, while the mesh dialled.
            guard syncState.queued.first == peer, current == nil, !starting else { continue }
            let code = base.map { record.copied[peer] != nil ? catchUp(peer: peer, base: $0) : rankPull(peer: peer, base: $0) }
            if code == .busy {
                Self.log(.busyWithAnother, peer: peer)
                return
            }
            syncState.queued.removeFirst()
            syncTriedAt[peer] = Self.now
            if code == .started {
                current = peer
                // Stamped by the done line (Record.finished), not here: a
                // run cut short is due again.
                record.catchingUp(peer)
                syncState.failed[peer] = nil
            } else {
                if base == nil { Self.log(.noMeshLink(seconds: 0), peer: peer) }
                syncState.failed[peer] = base == nil ? "unreachable" : "not_started"
            }
        }
    }

    /// Whether this device's catch-up moves files as well as notes.
    private var catchUpMovesFiles: Bool {
        #if os(macOS)
        return true
        #else
        let config = ConfigService.shared.config
        let full = YourDevicesLogic.keepsFullCopy(isDesktop: false, mobileVault: FipsMeshService.shared.kioskActive,
                                                  stored: config.keepFullCopy)
        return YourDevicesLogic.catchUpMovesFiles(fullCopy: full, isDesktop: false,
                                                  wifiOnly: config.fullCopyWifiOnly, onWiFi: onWiFi)
        #endif
    }

    /// Own devices' web domains learned over the mesh (CopyPeerDomainsC), by
    /// mesh npub, paired devices only. Never published (multi-Mac rules §3.3).
    static func peerDomains() -> [String: String] {
        guard let raw = CopyPeerDomainsC() else { return [:] }
        defer { free(raw) }
        guard let data = String(cString: raw).data(using: .utf8),
              let map = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return map
    }

    /// Dials, signs (a fresh start only) and calls the engine, retrying
    /// while the relay is still coming up.
    private func run(peer: String, fresh: Bool) async -> MeshCopyV2.StartResult {
        starting = true
        triedAt = Self.now
        defer { starting = false }
        if !RelayProcessManager.shared.isRunning, RelayProcessManager.shared.state != .booting {
            RelayProcessManager.shared.startRelay(config: ConfigService.shared.config)
        }
        let startedAt = Self.now
        var result = MeshCopyV2.StartResult.relayNotRunning
        // Whether the mesh ever gave a base in the wait (logged if not).
        var dialled = false
        while Self.now - startedAt < MeshCopyV2.relayWaitWindow {
            if let base = await Self.base(peer) {
                // Removed while this dialled.
                if let id = ArchyPeer.vaultID(peer), ConfigService.shared.config.archyLink(vaultID: id) == nil { return .failed(-1) }
                dialled = true
                // Signed right before the call: A wants it within 60 s.
                let signed = fresh ? Self.signedStart(base: base, peer: peer) : .signed("")
                guard case .signed(let auth) = signed else {
                    if case .notSigned(let why) = signed { Self.log(.notSigned(why), peer: peer) }
                    return .failed(-1)
                }
                let code = peer.withCString { p in
                    base.withCString { b in auth.withCString { a in StartCopyFromC(mutating(p), mutating(b), mutating(a)) } }
                }
                result = MeshCopyV2.StartResult(code: code)
                if result != .relayNotRunning { break }
            }
            try? await Task.sleep(nanoseconds: UInt64(MeshCopyV2.retryEvery) * 1_000_000_000)
        }
        if result.isRunning {
            let seenBefore = current == peer
            current = peer
            // `.busy`: the engine run began before this call, so its start
            // is unknown here and earns no G1 stamp (Tron L2).
            if result != .started, !seenBefore { currentStartedAt = nil }
            // The signed start is kept until the other device answers
            // (Record.answered): the engine taking the job is not an answer.
        } else if !dialled {
            Self.log(.noMeshLink(seconds: Self.now - startedAt), peer: peer)
            // No COPY line comes for a try that never reached the engine.
            missed(peer: peer)
        } else {
            RelayProcessManager.shared.addLog("Mesh copy: not started (\(result))", level: "ERROR")
        }
        return result
    }

    /// One line in the in-app log and the system log (fips-mesh).
    private static func log(_ why: MeshCopyV2.NotStarted, peer: String) {
        let line = why.line(peer: peer)
        RelayProcessManager.shared.addLog(line, level: why == .alreadyRunning || why == .busyWithAnother ? "INFO" : "ERROR")
        MeshDiagnostics.log(line)
    }

    /// The loopback base this device's mesh gives the peer's own-device
    /// port. Never log it: the path holds the ingress token.
    static func base(_ peer: String) async -> String? {
        #if os(iOS)
        return await FipsMeshService.shared.ingressURL(meshNpub: peer)?.absoluteString
        #else
        return await MacFipsMeshService.shared.ingressURL(meshNpub: peer)?.absoluteString
        #endif
    }

    private enum SignedStart { case signed(String), notSigned(String) }

    /// Base64 of the kind 27235 for POST <base>/copy/v2/start, signed by
    /// this device's own mesh key with `p` = A's mesh npub (`peer`), or why
    /// it couldn't be made. The owner's key is never used on the mesh
    /// (docs/MESH_COPY_V2_CONTRACT.md §2); A must have this device in its
    /// paired set.
    private static func signedStart(base: String, peer: String) -> SignedStart {
        guard let url = URL(string: base) else { return .notSigned("bad base") }
        guard let tags = MeshKeyAuth.copyStartTags(base: url, receiver: peer) else { return .notSigned("no start tags") }
        guard let auth = MeshKeySigner.authorization(kind: 27235, content: "", tags: tags) else {
            return .notSigned("no mesh key on this device")
        }
        return .signed(auth)
    }

    // MARK: Progress (COPY lines from the relay log)

    func handle(_ lines: [MeshCopyV2.Progress]) {
        for line in lines {
            let following = current != nil || record.pending != nil
            let peer = current ?? record.pending?.peer
            if line.isFinished { finished(line, peer: peer) } else if let peer { record.answered(line, peer: peer) }
            // Set before `progress`, which the copy screen follows.
            followReach(line, peer: peer)
            if following { progress = line }
            guard line.isFinished else { continue }
            // The engine leaves the copied settings (first copy and every
            // catch-up winner) in copy-settings.json: apply them now.
            CopySettingsSync.shared.applyFromFile()
            // And the accounts it brought over (§3.4): asked, never added
            // on their own.
            CopyAccountsSync.shared.refreshOffer()
        }
    }

    /// A copy or catch-up ended: into the record, and for Your Devices its
    /// failure kept until a later one ends well, then Sync now's next device.
    private func finished(_ line: MeshCopyV2.Progress, peer: String?) {
        if let peer {
            record.finished(line, peer: peer, now: Self.now,
                            startedAt: current == peer ? currentStartedAt : nil)
            syncState.failed[peer] = line.stage == "done" ? nil : (line.error.isEmpty ? "failed" : line.error)
        }
        current = nil
        if !syncState.queued.isEmpty { Task { await syncQueued() } }
    }

    /// Can't reach the device: keep trying every ~15 s for a few minutes,
    /// then show it failed. A copy moving again, or ending any other way,
    /// stops the tries.
    private func followReach(_ line: MeshCopyV2.Progress, peer: String?) {
        // Another device's catch-up says nothing about the pending copy.
        if let pending = record.pending, pending.peer != peer { return }
        if line.isFinished, line.error == "unreachable", let peer, record.pending != nil {
            missed(peer: peer)
            return
        }
        if unreachable != .none {
            if !line.isFinished { record.retryNow() }
            stopRetrying()
        }
        guard line.isFinished else { return }
        if let peer, record.pending != nil, let seconds = MeshCopyV2.againAfter(line.error, tries: restarts) {
            restarts += 1
            tryPending(peer: peer, in: seconds)
        } else {
            restarts = 0
        }
    }
}

/// The C entry points take `char*`; Go never writes to them.
private func mutating(_ p: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar> {
    UnsafeMutablePointer(mutating: p)
}
