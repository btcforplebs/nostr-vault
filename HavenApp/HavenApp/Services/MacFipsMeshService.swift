#if os(macOS)
import Foundation
import Security

/// The FIPS mesh in the Mac app: libnvfips (nvfips.h), the engine iPhone and
/// Android run, in place of the separate fipsv2-probe helper.
///
/// My Devices reach all of it: the engine starts with them as `own_devices`,
/// so it answers their offers alone, dials each one, and gives them this
/// Mac's relay port uncapped, as the helper's `serve --peer … --forward
/// 127.0.0.1:<relay port>` did. Everyone else (`strangers`) comes in through
/// the public seeds, capped, to Haven's mesh door (meshPlainPort, open while
/// SetMeshServingC(1)), as the iPhone kiosk's visitors do: blob reads and
/// owner-signed writes only, never the relay port. With no devices it does
/// not start, since an empty list would be open to anyone; only a `.fips`
/// page on screen runs one that reads and shares nothing (`MacPageEngine`). The vaults of
/// people you follow are read through the seeds with no dial (ingressURL).
@MainActor
final class MacFipsMeshService: ObservableObject {
    static let shared = MacFipsMeshService()

    struct Status: Decodable {
        var running: Bool
        var npub: String?
        var address: String?
        /// Npubs the engine is connected to now: My Devices' in-reach dots.
        var peers: [String]?
        /// Npubs reached end to end through a seed (no direct link).
        var sessions: [String]?
    }

    @Published private(set) var status: Status?
    @Published private(set) var starting = false
    @Published private(set) var lastError: String?

    /// The options the running engine started with (devices, relays, port).
    /// My Devices is fixed at start, so a change restarts the engine.
    private var runningKey: String?
    /// No devices listed, and the engine is up for the browser's pages only.
    private var pageEngine: UUID?
    /// The last start or stop sent to the engine; each new one waits for it.
    private var engineOp: Task<Void, Never>?
    /// Bumped by each sync; only the latest one reports back.
    private var syncGen = 0
    private var pollTimer: Timer?

    private init() {}

    /// The Mesh switch on the Mac. Off by default: the Mac starts sharing
    /// with its devices only when the owner turns it on.
    nonisolated private static let enabledKey = "fipsMesh.macEngine"
    @Published private(set) var enabled = UserDefaults.standard.bool(forKey: MacFipsMeshService.enabledKey)

    /// This Mac's mesh npub, from its stored key, so the page shows it (and
    /// refuses it as a device) before the first start: phones need it in
    /// My Devices before the Mac has anyone to start for.
    @Published private(set) var storedNpub: String? = UserDefaults.standard.string(forKey: MacFipsMeshService.ownNpubKey)
    var ownNpub: String? { status?.npub ?? storedNpub }
    nonisolated private static let ownNpubKey = "fipsMesh.macOwnNpub"

    var running: Bool { status?.running == true }

    /// Npubs on the mesh now, directly or through a seed, as the iPhone's
    /// `reachedNpubs`. Empty while the engine is not running.
    var reachedNpubs: Set<String> {
        guard let s = status, s.running else { return [] }
        return Set((s.peers ?? []) + (s.sessions ?? []))
    }

    /// Reads (or creates) the mesh key off the main thread, for the page.
    func loadOwnNpub() {
        guard storedNpub == nil else { return }
        Task {
            let npub = await Task.detached { Self.meshNpubFromKey() }.value
            guard let npub else { return }
            UserDefaults.standard.set(npub, forKey: Self.ownNpubKey)
            self.storedNpub = npub
        }
    }

    /// "Copy from my other vault" on a Mac: the copy reads the other vault
    /// through this Mac's mesh link, which only runs with the switch on (off
    /// by default). The person asked for it by picking Copy, so it goes on
    /// then, for them only (Logen, 2026-11-05). It used to stay off, the link
    /// refused (ingressURL), and setup always fell back to the relays.
    func turnOnForCopy() {
        guard !enabled else { return }
        setEnabled(true)
    }

    func setEnabled(_ on: Bool) {
        enabled = on
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        sync()
        FipsNodeSwitch.shared.meshSwitchChanged()
        // Nothing is listed: this Mac's mesh address goes in the media
        // servers only with its "Media over the Mesh" switch (MacMeshMediaSwitch,
        // Desktop Vaults P8, Beta, off by default).
    }

    /// Brings the engine in line with the switch and My Devices: starts it,
    /// restarts it with a changed list, or stops it. Called at launch, from
    /// the switch, and after each My Devices change.
    func sync() {
        // The relay's paired set: a removed device's mesh key and copy tokens
        // stop working at once.
        MeshDeviceSetSync.push()
        syncGen += 1
        let gen = syncGen
        lastError = nil
        let config = ConfigService.shared.config
        let options = enabled
            ? MeshDevicesLogic.macEngineOptions(devices: config.meshDevices, ownNpub: ownNpub, relays: [],
                                                meshDoorPort: config.meshPlainPort)
                .map { MeshDevicesLogic.withMacUdpPort($0, override: UserDefaults.standard.object(forKey: "meshUdpPort")) }
                // FIPS Node's two join.fips.network nodes beside the seeds.
                .map { MeshPublicBootstrap.applied(to: $0, ownNpub: ownNpub) }
            : nil
        guard let options, let port = UInt16(exactly: config.relayPort),
              let data = try? JSONSerialization.data(withJSONObject: options, options: .sortedKeys),
              let json = String(data: data, encoding: .utf8) else {
            if enabled {
                lastError = config.meshDevices.isEmpty
                    ? "Add a device under My Devices. Only your own devices can reach this Mac."
                    : "Could not start the mesh"
            }
            if runningKey != nil || running || pageEngine != nil { stopEngine() }
            return
        }
        let key = "\(json)|\(port)"
        guard key != runningKey else { return }
        let restart = runningKey != nil || running || pageEngine != nil
        pageEngine = nil
        runningKey = key
        starting = true
        let previous = engineOp
        let op = Task.detached(priority: .userInitiated) { () -> String? in
            await previous?.value
            if restart { Self.stopAndCloseDoor() }
            return Self.startAndShare(options: json, port: port)
        }
        engineOp = Task { _ = await op.value }
        Task { @MainActor in
            let error = await op.value
            guard gen == self.syncGen else { return }
            self.starting = false
            if let error {
                self.runningKey = nil
                self.lastError = error
            }
            self.refresh()
            self.startPolling()
        }
    }

    /// Reset Everything: the engine stops with the old key before
    /// `MeshIdentityReset` deletes it and the switch, so the page shows no npub.
    func stopForReset() {
        stopEngine()
        enabled = false
        storedNpub = nil
        FipsNodeSwitch.shared.meshSwitchChanged()
    }

    private func stopEngine() {
        runningKey = nil
        pageEngine = nil
        starting = false
        pollTimer?.invalidate()
        pollTimer = nil
        status = nil
        let previous = engineOp
        engineOp = Task.detached {
            await previous?.value
            Self.stopAndCloseDoor()
        }
    }

    /// Haven's mesh door closes with the engine, as on the iPhone.
    nonisolated private static func stopAndCloseDoor() {
        SetMeshServingC(0)
        NvFipsStop()
        MacPageEngine.isUp = false
    }

    private func startPolling() {
        guard pollTimer == nil, running else { return }
        pollTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func refresh() {
        // Reading a page is not "on the mesh": no device can reach this Mac.
        guard !MacPageEngine.isUp, let raw = NvFipsStatusJSON() else { return }
        defer { NvFipsFreeString(raw) }
        status = try? JSONDecoder().decode(Status.self, from: Data(String(cString: raw).utf8))
        if let npub = status?.npub, npub != storedNpub {
            UserDefaults.standard.set(npub, forKey: Self.ownNpubKey)
            storedNpub = npub
        }
        // No publish here: the photo node is listed only by an owner action
        // (the Mesh switch, Blossom settings), never by a poll or a launch.
    }

    /// Off the main thread: start can take seconds (relays, UDP bind).
    /// Nil on success, or the error in plain words.
    nonisolated private static func startAndShare(options: String, port: UInt16) -> String? {
        guard let nsec = meshNsec() else { return "Could not create the mesh key" }
        // FIPS's per-peer connected UDP socket stops rx on this Mac about a
        // second after the handshake (seen 2026-10-13). fips master turns it
        // on for macOS, so NvFipsStart sets FIPS_MACOS_CONNECTED_UDP=0 when
        // neither it nor FIPS_CONNECTED_UDP is set (fips-v2-android
        // keep_mac_connected_udp_off), so nothing is set here.
        let rc = NvFipsStart(nsec, options)
        guard rc == 0 else { return "Mesh did not start (\(rc))" }
        // Strangers' door: Haven's mesh port listens only while sharing.
        // Its NIP-42 AUTH is pinned to this device's mesh address
        // (haven-go mesh_door_relays.go), so Go gets the npub first.
        RelayProcessManager.handToGo(["HAVEN_MESH_NPUB": meshNpubFromKey() ?? ""])
        SetMeshServingC(1)
        let shared = NvFipsExport(port)
        guard shared == 0 else {
            stopAndCloseDoor()
            return "Could not share the relay (\(shared))"
        }
        print("FipsMesh: Mac engine live, own devices on relay port \(port), capped strangers on the mesh door")
        return nil
    }

    // MARK: - Reading another vault

    /// A loopback base, `http://127.0.0.1:<port>/<token>`, whose requests reach
    /// `meshNpub`'s vault over the mesh, or nil (the photo then loads from its
    /// URL). Only while the Mesh switch has the engine up: reading a vault
    /// never starts it. A vault outside My Devices is reached through the seeds with
    /// no dial (`read_anyone`). Can take ~10 s. Never log it: the path holds
    /// the ingress token.
    func ingressURL(meshNpub: String) async -> URL? {
        await siteIngress(meshNpub: meshNpub).url
    }

    /// `ingressURL`, saying why when there is none (the in-app browser's copy).
    /// `forPage`: a browser window asks, which may start the engine for its
    /// pages when no device is listed (`browsingEnded` stops it).
    func siteIngress(meshNpub: String, port: Int = FipsURL.meshPort, forPage: Bool = false) async -> MeshSiteIngress {
        // A vault on Archy: FIPS Node's way or none, whatever this switch says.
        if let archy = await ArchyVaultRoute.ingress(peer: meshNpub) { return archy }
        guard enabled else {
            MeshDiagnostics.log("mesh ingress to \(meshNpub.prefix(12))…: Mesh switch is off")
            return .meshOff
        }
        // FIPS Node runs: its tunnel reaches the vault (own devices and
        // strangers alike); the engine stays up only as this Mac's door.
        if let base = FipsNodeSwitch.ingressBase(meshNpub: meshNpub) { return .ready(base) }
        if forPage { startForPages() }
        guard runningKey != nil || (forPage && pageEngine != nil) else {
            MeshDiagnostics.log("mesh ingress to \(meshNpub.prefix(12))…: mesh engine not running\(lastError.map { " (\($0))" } ?? "")")
            return .engineOff
        }
        // After a start or restart in flight, not queued behind other reads.
        let previous = engineOp
        return await Task.detached(priority: .userInitiated) { () -> MeshSiteIngress in
            await previous?.value
            guard let port = UInt16(exactly: port) else { return .failed }
            var out: UnsafeMutablePointer<CChar>?
            let rc = NvFipsIngressPort(meshNpub, port, &out)
            guard rc == 0, let out else {
                MeshDiagnostics.log("mesh ingress to \(meshNpub.prefix(12))…: dial failed (rc \(rc): peer not connected or no route)")
                return MeshSiteIngress(failure: rc)
            }
            defer { NvFipsFreeString(out) }
            return URL(string: String(cString: out)).map(MeshSiteIngress.ready) ?? .failed
        }.value
    }

    // MARK: - Pages with no device listed

    /// Nothing to do when the engine is already up, or a device is listed.
    private func startForPages() {
        guard enabled, runningKey == nil, pageEngine == nil,
              let options = MeshDevicesLogic.macPageEngineOptions(devices: ConfigService.shared.config.meshDevices, ownNpub: ownNpub),
              let data = try? JSONSerialization.data(withJSONObject: options, options: .sortedKeys) else { return }
        let id = UUID()
        pageEngine = id
        let previous = engineOp
        engineOp = Task.detached(priority: .userInitiated) {
            await previous?.value
            guard !MacPageEngine.start(nsec: Self.meshNsec(), options: String(decoding: data, as: UTF8.self)) else { return }
            // Didn't start: the next page asks again.
            await MainActor.run { if self.pageEngine == id { self.pageEngine = nil } }
        }
    }

    /// The last browser window closed.
    func browsingEnded() {
        if pageEngine != nil { stopEngine() }
    }

    // MARK: - Mesh key

    /// This Mac's mesh npub from its stored key, without starting the engine.
    /// Creates the key if there is none yet, as a start would.
    nonisolated static func meshNpubFromKey() -> String? {
        guard let nsec = meshNsec(), let decoded = Bech32.decode(nsec), decoded.hrp == "nsec",
              decoded.data.count == 32,
              let pkCStr = withCStrings([decoded.hexString], { p in GetPublicKeyC(p[0]) })
        else { return nil }
        let pk = String(cString: pkCStr)
        free(pkCStr)
        guard let pubData = Bech32.hexToData(pk) else { return nil }
        return Bech32.encode(hrp: "npub", data: pubData)
    }

    // The mesh npub is the address the phones dial, so it must survive
    // restarts. It is its own key, not the owner's nsec, and never leaves this Mac.
    nonisolated private static let keychainQuery: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: MeshIdentityReset.keychainService,
        kSecAttrAccount as String: "mesh-nsec",
    ]

    nonisolated private static func meshNsec() -> String? {
        var query = keychainQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess, let data = item as? Data, let nsec = String(data: data, encoding: .utf8) {
            return nsec
        }
        // Only a key that is not there gets replaced: a read that failed
        // (a denied keychain prompt, say) must not change the mesh npub.
        guard status == errSecItemNotFound, let raw = NvFipsGenerateNsec() else { return nil }
        let nsec = String(cString: raw)
        NvFipsFreeString(raw)
        var insert = keychainQuery
        insert[kSecValueData as String] = Data(nsec.utf8)
        // Without a stored key the npub would change on every start.
        guard SecItemAdd(insert as CFDictionary, nil) == errSecSuccess else { return nil }
        return nsec
    }
}
#endif
