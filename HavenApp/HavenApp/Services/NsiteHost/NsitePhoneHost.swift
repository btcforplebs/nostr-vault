#if os(iOS)
import Foundation
import UIKit

/// Hosts the account's nsite from this iPhone at
/// `http://<FIPS Node npub>.fips:8080/`.
///
/// Nothing is picked or signed here: the site was published from the Mac
/// (NsiteHost), and its kind 15128 manifest and files reach this phone's
/// Vault like the rest of the account. This serves the newest manifest in
/// the phone's Vault from the Vault's own Blossom store, with the Mac's
/// NsiteServer. Nostr Vault is only a client of FIPS Node: it binds the
/// node's mesh address and asks the bridge to `listen` on 8080.
///
/// iOS freezes the app off screen, so this serves while Nostr Vault is
/// open, the same as the Vault on a charger (FipsMeshService kiosk mode):
/// the screen stays on, a short trip out (MeshKeepWarm.grace) keeps
/// serving, a longer one stops and serving comes back with the app.
@MainActor
final class NsitePhoneHost: ObservableObject {
    static let shared = NsitePhoneHost()

    enum Phase: Equatable {
        case loading
        /// No kind 15128 from this account in the phone's Vault.
        case noSite
        case ready(files: Int, onPhone: Int)
        case working(String)
        case hosting(link: String, files: Int, onPhone: Int)
        /// Was hosting; Nostr Vault left the screen. Comes back with it.
        case paused
        case failed(String)
    }

    @Published private(set) var phase: Phase = .loading

    private var manifest: [String: String] = [:]
    private var onPhone = 0
    private var mesh: NsiteServer?
    private var boundAddress: String?
    private var renew: Timer?
    /// The owner tapped Host and hasn't tapped Stop.
    private var wanted = false
    private var observers: [NSObjectProtocol] = []
    private var leaveTask: UIBackgroundTaskIdentifier = .invalid
    private var trip = 0
    /// Bumped by every stop: a serve that awaited across one stands down.
    private var run = 0

    private init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appLeft() }
        })
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appBack() }
        })
    }

    private var config: HavenConfig { ConfigService.shared.config }

    // MARK: - The site

    /// Reads the newest root site the account has in this phone's Vault and
    /// counts the files the Vault holds.
    func load() {
        guard mesh == nil, !wanted else { return }
        phase = .loading
        Task {
            let hex = ConfigService.shared.activeAccountHexPubkey
            guard !hex.isEmpty else { phase = .noSite; return }
            let found = await NostrService.shared.fetchEvents(
                filter: ["kinds": [NsiteHostLogic.rootSiteKind], "authors": [hex], "limit": 5],
                from: [config.nostrURL], includeLoopback: true)
            let newest = found.filter { $0.pubkey == hex && $0.kind == NsiteHostLogic.rootSiteKind }
                .max { $0.created_at != $1.created_at ? $0.created_at < $1.created_at : $0.id > $1.id }
            guard let newest else { manifest = [:]; phase = .noSite; return }
            let map = NsiteHostLogic.pathMap(fromTags: newest.tags)
            guard !map.isEmpty else { manifest = [:]; phase = .noSite; return }
            manifest = map
            let blobs = NsiteHostLogic.blobs(of: map)
            onPhone = await Self.countOnPhone(blobs)
            guard !wanted, mesh == nil else { return }
            phase = .ready(files: blobs.count, onPhone: onPhone)
        }
    }

    // MARK: - Host

    func host() {
        guard !manifest.isEmpty else { return }
        wanted = true
        phase = .working("Checking FIPS Node…")
        Task {
            guard wanted else { return }
            guard let node = await NsiteNodeBridge.status() else {
                fail("FIPS Node isn't running. Start it, then host again."); return
            }
            guard let link = NsiteHostLogic.link(nodeNpub: node.npub) else {
                fail("FIPS Node didn't give its address."); return
            }
            guard wanted, UIApplication.shared.applicationState != .background else { return }
            await serveMesh(address: node.address, link: link)
        }
    }

    func stopHosting() {
        let was = mesh != nil
        wanted = false
        stopServing()
        if was { Task { await NsiteNodeBridge.unlisten() } }
        load()
    }

    private func fail(_ why: String) {
        wanted = false
        stopServing()
        phase = .failed(why)
    }

    /// Binds the node's mesh address on :8080, then asks the bridge to let
    /// the mesh in.
    private func serveMesh(address: String, link: String) async {
        let gen = run
        let b = Self.blossom()
        let base = await b.localBlossomURL()
        let session = b.localhostSession
        // A stop or a pause while awaiting wins (Tron, #4004).
        guard wanted, gen == run, UIApplication.shared.applicationState != .background else { return }
        mesh?.stop()
        boundAddress = address
        do {
            mesh = try NsiteServer(manifest: manifest, host: address, port: NsiteHostLogic.meshPort,
                                   blob: { sha in await Self.vaultBlob(sha, base: base, session: session) },
                                   onEvent: { [weak self] ev in
                Task { @MainActor in
                    guard let self else { return }
                    switch ev {
                    case .ready: await self.listen(link: link)
                    case .failed(let m): self.fail("Couldn't serve on the mesh address: \(m)")
                    }
                }
            })
        } catch { fail("Couldn't serve on the mesh address.") }
    }

    private func listen(link: String) async {
        guard wanted, mesh != nil else { return }
        switch await NsiteNodeBridge.listen() {
        case .ok:
            guard wanted, mesh != nil else { return }
            phase = .hosting(link: link, files: NsiteHostLogic.blobs(of: manifest).count, onPhone: onPhone)
            ScreenAwake.set(nsite: true)
            startRenewing(link: link)
        case .refused(let why):
            fail("FIPS Node refused port \(NsiteHostLogic.meshPort) (\(why)).")
        case .none:
            fail("FIPS Node didn't answer. Update it, then host again.")
        }
    }

    /// iPhone keeps a listen 10 minutes; renewing every 3 also notices a
    /// node restart that moved the address, and binds again.
    private func startRenewing(link: String) {
        renew?.invalidate()
        renew = Timer.scheduledTimer(withTimeInterval: 180, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.wanted, self.mesh != nil else { return }
                if let node = await NsiteNodeBridge.status(), node.address != self.boundAddress {
                    await self.serveMesh(address: node.address, link: NsiteHostLogic.link(nodeNpub: node.npub) ?? link)
                } else {
                    await self.listen(link: link)
                }
            }
        }
    }

    private func stopServing() {
        renew?.invalidate(); renew = nil
        mesh?.stop(); mesh = nil
        boundAddress = nil
        run += 1
        ScreenAwake.set(nsite: false)
    }

    // MARK: - Off screen

    /// A short trip out keeps serving; past the grace, stop and unlisten
    /// (iOS would freeze the socket anyway).
    private func appLeft() {
        guard wanted, mesh != nil else { return }
        trip += 1
        let mine = trip
        endLeaveTask()
        leaveTask = UIApplication.shared.beginBackgroundTask(withName: "nsite-host-leave") { [weak self] in
            MainActor.assumeIsolated {
                self?.pauseIfAway(mine)
                self?.endLeaveTask()
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + MeshKeepWarm.grace) { [weak self] in
            self?.pauseIfAway(mine)
        }
    }

    private func pauseIfAway(_ mine: Int) {
        guard mine == trip else { return }
        guard wanted, mesh != nil, UIApplication.shared.applicationState == .background else {
            endLeaveTask(); return
        }
        stopServing()
        phase = .paused
        print("NsiteHost: Nostr Vault left the screen, site paused")
        // The unlisten goes out inside the background task, then it ends.
        Task {
            await NsiteNodeBridge.unlisten()
            if mine == self.trip { self.endLeaveTask() }
        }
    }

    private func appBack() {
        trip += 1
        endLeaveTask()
        guard wanted, mesh == nil, phase == .paused else { return }
        host()
    }

    private func endLeaveTask() {
        guard leaveTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(leaveTask)
        leaveTask = .invalid
    }

    // MARK: - The phone's Vault

    nonisolated private static var workDir: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NsiteHost", isDirectory: true)
    }

    private static func blossom() -> BlossomService {
        BlossomService(configService: ConfigService.shared, nostrService: NostrService.shared)
    }

    /// How many of `blobs` the phone's Vault holds (HEAD by hash).
    private static func countOnPhone(_ blobs: [String]) async -> Int {
        let b = blossom()
        let base = await b.localBlossomURL()
        let session = b.localhostSession
        var n = 0
        for sha in blobs {
            guard let url = URL(string: "\(base)/\(sha)") else { continue }
            var req = URLRequest(url: url)
            req.httpMethod = "HEAD"
            req.timeoutInterval = 5
            if let (_, resp) = try? await session.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200 { n += 1 }
        }
        return n
    }

    /// A blob from the Vault's own Blossom store (`base`), by hash, as a
    /// file: downloaded once to disk (never into memory), kept only when it
    /// hashes to its name, then served from there.
    nonisolated private static func vaultBlob(_ sha: String, base: String, session: URLSession) async -> URL? {
        let dir = workDir.appendingPathComponent("blobs", isDirectory: true)
        let dest = dir.appendingPathComponent(sha)
        if FileManager.default.fileExists(atPath: dest.path) { return dest }
        guard let url = URL(string: "\(base)/\(sha)"),
              let (tmp, resp) = try? await session.download(from: url),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard NsiteHostLogic.sha256(ofFile: tmp) == sha else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.moveItem(at: tmp, to: dest)
        return FileManager.default.fileExists(atPath: dest.path) ? dest : nil
    }
}
#endif
