#if os(iOS)
import Foundation
import UIKit

/// Hosts the account's nsites from this iPhone, each at
/// `http://<FIPS Node npub>.fips:<port>/`.
///
/// Nothing is picked or signed here: sites are published from the Mac
/// (NsiteHost), and their manifests (kind 15128 and 35128) and files reach
/// this phone's Vault like the rest of the account. This lists them, gives
/// each its own port on this phone, and serves the ones that are on from the
/// Vault's own Blossom store (`NsiteRunner`). A newer version is served only
/// once every one of its files is here; until then the old one stays up.
///
/// iOS freezes the app off screen, so this serves while Nostr Vault is
/// open, the same as the Vault on a charger (FipsMeshService kiosk mode):
/// the screen stays on, a short trip out (MeshKeepWarm.grace) keeps
/// serving, a longer one stops and serving comes back with the app.
@MainActor
final class NsitePhoneHost: ObservableObject {
    static let shared = NsitePhoneHost()

    /// How often the Vault is asked for newer versions while a site is on.
    private static let syncEvery: TimeInterval = 180

    @Published private(set) var book = NsiteBook()
    @Published private(set) var states: [String: NsiteRunner.State] = [:]
    /// The sites switched on since the app opened.
    @Published private(set) var wanted: Set<String> = []
    /// How many of a site's files this phone holds.
    @Published private(set) var held: [String: Int] = [:]
    /// A newer version that isn't all here yet: files here, files in all.
    @Published private(set) var coming: [String: Coming] = [:]
    /// Were on; Nostr Vault left the screen. Come back with it.
    @Published private(set) var paused = false
    /// The Vault was asked at least once.
    @Published private(set) var loaded = false
    @Published private(set) var problem: String?

    struct Coming: Equatable { var here: Int; var total: Int }

    private var unreadable = false
    private var timer: Timer?
    private var looking = false
    private var lookAgain = false
    private var syncing = false
    private var synced: Date?
    private var observers: [NSObjectProtocol] = []
    private var leaveTask: UIBackgroundTaskIdentifier = .invalid
    private var trip = 0

    private lazy var runner = NsiteRunner(
        listen: { await NsiteNodeBridge.listen($0) },
        unlisten: { await NsiteNodeBridge.unlisten($0) },
        blob: { await NsiteVault.blob($0, cachedIn: Self.blobDir) },
        onChange: { [weak self] states in
            self?.states = states
            ScreenAwake.set(nsite: states.values.contains { if case .hosting = $0 { return true }; return false })
        })

    nonisolated private static var blobDir: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NsiteHost/blobs", isDirectory: true)
    }
    private let file = NsiteBookFile(url: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("NsiteHostSites.json"))

    private init() {
        do {
            book = try file.load()
            let sites = book.sites
            Task.detached(priority: .utility) { NsiteVault.prune(Self.blobDir, keeping: sites) }
        } catch {
            unreadable = true
            problem = NsiteBookFile.unreadableLine
        }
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
    private var account: String { ConfigService.shared.activeAccountHexPubkey.lowercased() }
    private var offScreen: Bool { UIApplication.shared.applicationState == .background }

    /// The active account's sites, and any other account's that are on.
    var shown: [NsiteSite] { book.sites.filter { $0.account == account || wanted.contains($0.key) } }

    func filesLine(_ site: NsiteSite) -> String? {
        held[site.key].map { NsiteHostLogic.phoneFilesLine(onPhone: $0, total: NsiteHostLogic.blobs(of: site.version.paths).count) }
    }

    // MARK: - The list

    @discardableResult
    private func change(_ edit: (inout NsiteBook) -> Void) -> Bool {
        guard !unreadable else { return false }
        var next = book
        edit(&next)
        guard next != book else { return true }
        do { try file.save(next) } catch { problem = NsiteBookFile.notSavedLine; return false }
        book = next
        return true
    }

    /// The app delegate's one line. After launch, starts the sites that were
    /// on, if the owner asked for that; else nothing. With FIPS Node not up
    /// yet, `look` keeps trying.
    static func appOpened() { Task { shared.startSaved() } }

    private func startSaved() {
        let start = book.toStart
        guard !start.isEmpty else { return }
        wanted.formUnion(start.map(\.key))
        if offScreen { paused = true } else { look() }
    }

    func setStartWithApp(_ on: Bool) { change { $0.setStartWithApp(on, running: wanted) } }

    func setOn(_ key: String, _ on: Bool) {
        problem = nil
        guard book.site(key) != nil else { return }
        if on {
            guard wanted.contains(key) || wanted.count < NsiteHostLogic.maxOn else { problem = NsiteHostLogic.maxOnLine; return }
            guard change({ $0.set(key, on: true) }) else { return }
            wanted.insert(key)
        } else {
            wanted.remove(key)
            runner.stop(key)
            change { $0.set(key, on: false) }
            if wanted.isEmpty { paused = false }
        }
        look()
    }

    // MARK: - From the phone's Vault

    func load() { Task { await sync() } }

    /// Lists sites new to this phone (off, each with its own port), counts
    /// their files, and moves to a newer version once all of it is here.
    private func sync() async {
        guard !syncing, !unreadable else { return }
        syncing = true
        defer { syncing = false; loaded = true }
        let account = account
        guard !account.isEmpty else { return }
        let kinds = [NsiteHostLogic.rootSiteKind, NsiteHostLogic.namedSiteKind]
        let found = await NsiteVault.manifests(account: account, kinds: kinds, from: [config.nostrURL])
        let mine = book.sites.filter { $0.account == account }
        let deletes = await NsiteVault.deletes(account: account, sites: mine.map { ($0.d, $0.version.id) } + found.map { ($0.d, $0.version.id) })
        synced = Date()
        for site in mine where deletes.covers(account: account, d: site.d, version: site.version) { takeDown(site.key) }
        for m in found where !deletes.covers(account: account, d: m.d, version: m.version) {
            let key = NsiteBook.key(account: account, d: m.d)
            let name = m.title ?? (m.d.isEmpty ? "My site" : m.d)
            if let site = book.site(key) {
                await take(m.version, name: name, for: site)
            } else {
                change { _ = $0.add(account: account, d: m.d, name: name, version: m.version, bytes: 0) }
            }
            await count(key)
        }
    }

    /// Deleted on another device: stops serving here and leaves the list.
    private func takeDown(_ key: String) {
        if wanted.contains(key) { setOn(key, false) }
        change { $0.delete(key) }
        held[key] = nil
        coming[key] = nil
    }

    /// The gate on a newer version: every file on the phone and hashing to
    /// its name, then saved and swapped in one step.
    private func take(_ newest: NsiteVersion, name: String, for site: NsiteSite) async {
        let key = site.key
        guard newest.isNewer(than: site.version) else { coming[key] = nil; return }
        let blobs = NsiteHostLogic.blobs(of: newest.paths)
        var here = Set<String>()
        for sha in blobs where await NsiteVault.blob(sha, cachedIn: Self.blobDir) != nil { here.insert(sha) }
        guard NsiteHostLogic.phoneVersion(serving: site.version, newest: newest, held: here) == newest else {
            coming[key] = Coming(here: here.count, total: blobs.count)
            return
        }
        guard change({ $0.set(key, version: newest, bytes: 0); $0.rename(key, to: name) }) else { return }
        runner.swap(key, paths: newest.paths)
        coming[key] = nil
    }

    private func count(_ key: String) async {
        guard let site = book.site(key) else { return }
        let sizes = await NsiteVault.held(NsiteHostLogic.blobs(of: site.version.paths))
        held[key] = sizes.count
        let bytes = sizes.values.reduce(0, +)
        guard let now = book.site(key), now.version == site.version, now.bytes != bytes else { return }
        change { $0.set(key, version: now.version, bytes: bytes) }
    }

    // MARK: - Serving

    /// Brings what is up in line with what is on. Runs on every switch and
    /// every `lookEvery` while a site is on.
    private func look() {
        guard !looking else { lookAgain = true; return }
        looking = true
        Task {
            repeat {
                lookAgain = false
                var node: (npub: String, address: String, run: String?)?
                if !wanted.isEmpty, !paused {
                    node = await NsiteNodeBridge.status()
                    // One lost datagram doesn't take the sites down.
                    if node == nil { node = await NsiteNodeBridge.status() }
                }
                // A stop or a pause while awaiting wins (Tron, #4004).
                guard !paused, !offScreen || leaveTask != .invalid else { break }
                let sites = book.sites.filter { wanted.contains($0.key) }
                if let node {
                    runner.serve(sites, node: (node.npub, node.address))
                } else {
                    runner.stopAll(sites.map(\.key), why: "FIPS Node isn't running. The site comes back when it is.", nodeGone: true)
                }
            } while lookAgain
            looking = false
            keepLooking(!wanted.isEmpty && !paused)
            if !wanted.isEmpty, !paused, Date().timeIntervalSince(synced ?? .distantPast) >= Self.syncEvery { await sync() }
        }
    }

    private func keepLooking(_ on: Bool) {
        guard on else { timer?.invalidate(); timer = nil; return }
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: NsiteRunner.lookEvery, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.look() }
        }
    }

    // MARK: - Off screen

    /// A short trip out keeps serving; past the grace, stop and unlisten
    /// (iOS would freeze the sockets anyway).
    private func appLeft() {
        guard !wanted.isEmpty, !paused else { return }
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
        guard !wanted.isEmpty, !paused, offScreen else { endLeaveTask(); return }
        paused = true
        keepLooking(false)
        for key in wanted { runner.stop(key) }
        print("NsiteHost: Nostr Vault left the screen, sites paused")
        // The unlistens go out inside the background task, then it ends.
        Task {
            await runner.settle()
            if mine == self.trip { self.endLeaveTask() }
        }
    }

    private func appBack() {
        trip += 1
        endLeaveTask()
        guard paused else { return }
        paused = false
        look()
    }

    private func endLeaveTask() {
        guard leaveTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(leaveTask)
        leaveTask = .invalid
    }
}
#endif
