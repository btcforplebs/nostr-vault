#if os(macOS)
import AppKit
import Combine
import Foundation

/// Hosts nsites from this Mac, each at `http://<FIPS Node npub>.fips:<port>/`.
///
/// The standard nsite (NIP-5A): Add and Update put every file into the
/// Vault's own Blossom store by sha256, sign one manifest with the account
/// (the normal signer, never the node key; kind 35128 with the site's `d`, or
/// 15128 for the root site from before there were several) and send it to the
/// account's relays. This Mac then serves its node's mesh address from that
/// manifest and those blobs, one port per site (`NsiteRunner`). Nostr Vault
/// is only a client of FIPS Node: the node owns the address.
///
/// The list is saved (`NsiteBook`), so a site keeps its name, port and
/// switch. Only `publish(name:)`, a tap in the preview, ever asks for a
/// signature; starting sites as the app opens serves what was already signed.
@MainActor
final class NsiteHost: ObservableObject {
    static let shared = NsiteHost()

    /// A picked folder on its way to being a new site, or a new version.
    enum Draft: Equatable {
        case none
        case preparing
        /// On loopback; nothing saved or published yet.
        case previewing(Preview)
        case working(String)
        case failed(String)
    }

    struct Preview: Equatable {
        let url: URL
        let fileCount: Int
        let suggestedName: String
        /// The site being updated and what would change, nil for a new site.
        let update: Update?

        struct Update: Equatable {
            let name: String
            /// Against the version this update replaces.
            let changes: NsiteHostLogic.Changes
            /// Set when that isn't the version on this Mac: the owner
            /// confirms before anything is signed.
            let replaceLine: String?
            let tooFarAheadLine: String?
        }
    }

    @Published private(set) var draft: Draft = .none
    @Published private(set) var book = NsiteBook()
    @Published private(set) var states: [String: NsiteRunner.State] = [:]
    /// The sites switched on since the app opened.
    @Published private(set) var wanted: Set<String> = []
    /// "7 of 9 files …" for a site whose files aren't all in the Vault.
    @Published private(set) var missing: [String: String] = [:]
    /// One line about the last thing that didn't work outside a draft.
    @Published private(set) var problem: String?
    /// The saved list is there but can't be read: nothing may change it.
    private(set) var unreadable = false

    private var files: [(file: NsiteHostLogic.SiteFile, url: URL)] = []
    private var updating: String?
    /// The version named in the preview, the only one an update may replace.
    private var base: NsiteVersion?
    /// The publish under way got its signature.
    private var signed = false
    private var preview: NsiteServer?
    private var pickRun = 0
    private var timer: Timer?
    private var link: AnyCancellable?
    private var looking = false
    private var lookAgain = false
    /// The sites whose delete is waiting for its signature.
    @Published private(set) var deleting: Set<String> = []
    private var deletesAsked: Date?
    /// How often the Vault is asked for deletes while a site is on.
    private static let deletesEvery: TimeInterval = 180

    private lazy var runner = NsiteRunner(
        listen: { await NsiteNodeBridge.listen($0) },
        unlisten: { await NsiteNodeBridge.unlisten($0) },
        blob: { await NsiteVault.blob($0, cachedIn: Self.blobDir) },
        onChange: { [weak self] in self?.states = $0 })

    nonisolated private static var support: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }
    nonisolated private static var workDir: URL { support.appendingPathComponent("NsiteHost", isDirectory: true) }
    nonisolated private static var blobDir: URL { workDir.appendingPathComponent("blobs", isDirectory: true) }
    private let file = NsiteBookFile(url: NsiteHost.support.appendingPathComponent("NsiteHostSites.json"))

    private init() {
        do {
            book = try file.load()
            let sites = book.sites
            Task.detached(priority: .utility) { NsiteVault.prune(Self.blobDir, keeping: sites) }
        } catch {
            unreadable = true
            problem = NsiteBookFile.unreadableLine
        }
    }

    private var config: HavenConfig { ConfigService.shared.config }
    private var account: String { ConfigService.shared.activeAccountHexPubkey.lowercased() }

    /// The active account's sites, and any other account's that are on.
    var shown: [NsiteSite] { book.sites.filter { $0.account == account || wanted.contains($0.key) } }

    func isYours(_ site: NsiteSite) -> Bool { site.account == account }

    /// Add and Update need an account that signs with a remote signer.
    var mayHost: Bool { !unreadable && NsiteHostLogic.mayHost(signingMode: config.activeSigningMode()) }

    // MARK: - The list

    /// Changes the list and saves it. False, with the list as it was, when it can't be saved.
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
    /// on, if the owner asked for that; else nothing. Never signs. With FIPS
    /// Node not up yet, `look` keeps trying.
    static func appOpened() { Task { shared.startSaved() } }

    private func startSaved() {
        let start = book.toStart
        guard !start.isEmpty else { return }
        wanted.formUnion(start.map(\.key))
        look()
    }

    func setStartWithApp(_ on: Bool) { change { $0.setStartWithApp(on, running: wanted) } }

    func setOn(_ key: String, _ on: Bool) {
        problem = nil
        guard let site = book.site(key) else { return }
        guard on else {
            wanted.remove(key)
            missing[key] = nil
            runner.stop(key)
            change { $0.set(key, on: false) }
            look()
            return
        }
        guard wanted.contains(key) || wanted.count < NsiteHostLogic.maxOn else { problem = NsiteHostLogic.maxOnLine; return }
        guard change({ $0.set(key, on: true) }) else { return }
        wanted.insert(key)
        look()
        countFiles(site)
    }

    func rename(_ key: String, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        problem = nil
        change { $0.rename(key, to: name) }
    }

    /// Whether Remove deletes the site on every device: only its own account,
    /// with its remote signer, can sign that. Else it only leaves this list.
    func deletesEverywhere(_ site: NsiteSite) -> Bool { isYours(site) && mayHost }

    /// Down at once. Then off the list, once the delete is signed and sent.
    func remove(_ key: String) {
        guard let site = book.site(key), !deleting.contains(key) else { return }
        setOn(key, false)
        guard deletesEverywhere(site) else { change { $0.remove(key) }; return }
        let lock = ModePostPublisher.lockAccount(configService: ConfigService.shared)
        deleting.insert(key)
        Task {
            defer { deleting.remove(key) }
            do {
                try await NsiteManifestPublisher.delete(site, lock: lock)
                change { $0.delete(key) }
            } catch {
                problem = "\(site.name) is off, but not removed: your remote signer didn't sign the delete. Try Remove again."
            }
        }
    }

    /// Takes down the sites that were deleted on another device.
    private func applyDeletes() async {
        // The Vault isn't up yet: ask at the next look.
        guard RelayProcessManager.shared.isRunning else { return }
        deletesAsked = Date()
        for (account, sites) in Dictionary(grouping: book.sites, by: \.account) {
            let deletes = await NsiteVault.deletes(account: account, sites: sites.map { ($0.d, $0.version.id) })
            for site in sites where deletes.covers(account: account, d: site.d, version: site.version) {
                // Published again meanwhile: a new site.
                guard book.site(site.key)?.version == site.version else { continue }
                if wanted.contains(site.key) { setOn(site.key, false) }
                change { $0.delete(site.key) }
            }
        }
    }

    /// The account's root site was hosted before there was a list, or taken
    /// off it: the button puts it back, on the same port.
    var removedRoot: Bool { book.canPutBack(NsiteBook.key(account: account, d: "")) }

    /// The section is on screen: what another device deleted goes, and a
    /// root site from before the list comes in.
    func appeared() {
        Task {
            await applyDeletes()
            findRoot()
        }
    }

    func putBackRoot() {
        let key = NsiteBook.key(account: account, d: "")
        change { $0.allowRoot(key) }
        findRoot()
    }

    /// Shown for a root site without a title; never published as one.
    private static let rootName = "My site"

    /// Lists the root site this account already published, off, so its link
    /// on port 8080 stays the same.
    func findRoot() {
        let account = account
        let key = NsiteBook.key(account: account, d: "")
        guard mayHost, !account.isEmpty, book.site(key) == nil, book.removed[key] == nil else { return }
        Task {
            let found = await NsiteVault.manifests(account: account, kinds: [NsiteHostLogic.rootSiteKind], from: [config.nostrURL])
            guard let root = found.first else { return }
            let deletes = await NsiteVault.deletes(account: account, sites: [("", root.version.id)])
            guard !deletes.covers(account: account, d: "", version: root.version) else { return }
            let sizes = await NsiteVault.held(NsiteHostLogic.blobs(of: root.version.paths))
            guard book.removed[key] == nil else { return }
            change { $0.add(account: account, d: "", name: root.title ?? Self.rootName, version: root.version,
                            bytes: sizes.values.reduce(0, +)) }
        }
    }

    private func countFiles(_ site: NsiteSite) {
        let blobs = NsiteHostLogic.blobs(of: site.version.paths)
        Task {
            let held = await NsiteVault.held(blobs).count
            guard wanted.contains(site.key) else { return }
            missing[site.key] = held < blobs.count
                ? "\(held) of \(blobs.count) files are in this Mac's Vault. Use Update to add the rest." : nil
        }
    }

    // MARK: - Serving

    /// Brings what is up in line with what is on. Runs on every switch, every
    /// `lookEvery` while a site is on, and when the link to FIPS Node changes.
    private func look() {
        guard !looking else { lookAgain = true; return }
        looking = true
        Task {
            repeat {
                lookAgain = false
                if !wanted.isEmpty, Date().timeIntervalSince(deletesAsked ?? .distantPast) >= Self.deletesEvery { await applyDeletes() }
                // Always, also with nothing on: the runner stops what is left.
                // The node and its address come only from the checked link: a
                // signed hello by the pinned node, the address from its npub.
                let state = wanted.isEmpty ? .unknown : await FipsNodeLink.shared.refresh()
                let sites = book.sites.filter { wanted.contains($0.key) }
                if case let .connected(npub, address) = state {
                    runner.serve(sites, node: (npub, address))
                } else {
                    // Not the checked node any more: down rather than serve a link it can't answer.
                    runner.stopAll(sites.map(\.key), why: Self.notLinkedLine(state), nodeGone: true)
                }
            } while lookAgain
            looking = false
            keepLooking(!wanted.isEmpty)
        }
    }

    private func keepLooking(_ on: Bool) {
        guard on else { timer?.invalidate(); timer = nil; link = nil; return }
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: NsiteRunner.lookEvery, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.look() }
        }
        link = FipsNodeLink.shared.$state.dropFirst().removeDuplicates().sink { [weak self] _ in
            Task { @MainActor in self?.look() }
        }
    }

    private static func notLinkedLine(_ s: FipsNodeLinkLogic.State) -> String {
        switch s {
        case .notYours: return "This isn't your FIPS Node. Check the FIPS Node section above."
        case .tooOld: return "Update FIPS Node, and the site comes back."
        default: return "FIPS Node isn't running. The site comes back when it is."
        }
    }

    // MARK: - Pick and preview

    /// A folder with index.html at its root, or a .zip of one: a new site, or
    /// the next version of `updating`, which stays up meanwhile.
    func pick(updating key: String? = nil) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.folder, .zip]
        panel.allowsMultipleSelection = false
        panel.prompt = "Preview"
        panel.message = "Choose a site folder (index.html at the top) or a .zip of one."
        guard panel.runModal() == .OK, let picked = panel.url else { return }
        // A publish that is waiting for its signature keeps its own files.
        if case .working = draft { return }
        cancel()
        problem = nil
        updating = key
        draft = .preparing
        let run = pickRun
        Task.detached {
            let result = Self.copyIn(picked)
            await MainActor.run {
                guard run == self.pickRun else { return }
                Task { await self.prepared(result, name: picked.deletingPathExtension().lastPathComponent) }
            }
        }
    }

    enum NsiteError: Error { case message(String) }

    /// The pick copied into the app's own folder (a zip unpacked), so what
    /// is previewed is exactly what gets hosted.
    nonisolated private static func copyIn(_ picked: URL) -> Result<(URL, [(file: NsiteHostLogic.SiteFile, url: URL)]), NsiteError> {
        let fm = FileManager.default
        let dest = workDir.appendingPathComponent("site", isDirectory: true)
        // Only the last pick: hosted sites are served from `blobs` beside it.
        try? fm.removeItem(at: dest)
        do { try fm.createDirectory(at: workDir, withIntermediateDirectories: true) } catch { return .failure(.message("Couldn't make a folder for the site.")) }
        let access = picked.startAccessingSecurityScopedResource()
        defer { if access { picked.stopAccessingSecurityScopedResource() } }
        if picked.pathExtension.lowercased() == "zip" {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            p.arguments = ["-x", "-k", picked.path, dest.path]
            do { try p.run(); p.waitUntilExit() } catch { return .failure(.message("Couldn't open the zip.")) }
            guard p.terminationStatus == 0 else { return .failure(.message("Couldn't open the zip.")) }
        } else {
            do { try fm.copyItem(at: picked, to: dest) } catch { return .failure(.message("Couldn't read the folder.")) }
        }
        guard let root = NsiteHostLogic.siteRoot(in: dest) else {
            return .failure(.message("No index.html at the top of the site."))
        }
        let files = NsiteHostLogic.scan(root: root)
        guard !files.isEmpty else { return .failure(.message("The site has no files.")) }
        return .success((root, files))
    }

    private func prepared(_ result: Result<(URL, [(file: NsiteHostLogic.SiteFile, url: URL)]), NsiteError>, name: String) async {
        let run = pickRun
        switch result {
        case .failure(.message(let m)): draft = .failed(m)
        case .success(let (_, files)):
            if let site = updating.flatMap(book.site) {
                do {
                    let seen = try await newest(site.d, account: site.account, over: site.version)
                    guard run == pickRun else { return }
                    base = seen ?? site.version
                } catch {
                    guard run == pickRun else { return }
                    draft = .failed(error.localizedDescription + Self.unchangedLine)
                    return
                }
            }
            self.files = files
            showPreview(name: name, again: false)
        }
    }

    /// Serves the picked files on loopback and opens the sheet. `again`: the
    /// owner agreed to replace a version, and then a newer one turned up.
    private func showPreview(name: String, again: Bool) {
        do {
            // The preview runs the same manifest routing, from the picked files.
            let local = Dictionary(files.map { ($0.file.sha256, $0.url) }, uniquingKeysWith: { a, _ in a })
            let map = Self.paths(files)
            let run = pickRun, count = files.count
            let update = updating.flatMap(book.site).map { site in
                let base = base ?? site.version
                return Preview.Update(
                    name: site.name, changes: .init(from: base.paths, to: map),
                    replaceLine: base == site.version ? nil : NsiteHostLogic.replaceLine(date: Self.date(of: base), again: again),
                    tooFarAheadLine: Self.tooFarAheadLine(base))
            }
            preview = try NsiteServer(manifest: map, host: nil, port: 0,
                                      blob: { sha in local[sha] },
                                      onEvent: { [weak self] ev in
                Task { @MainActor in
                    guard let self, run == self.pickRun, self.draft == .preparing else { return }
                    switch ev {
                    case .ready(let port):
                        if let url = URL(string: "http://127.0.0.1:\(port)/") {
                            self.draft = .previewing(Preview(url: url, fileCount: count, suggestedName: name, update: update))
                        }
                    case .failed(let m): self.draft = .failed("Preview couldn't start: \(m)")
                    }
                }
            })
        } catch { draft = .failed("Preview couldn't start.") }
    }

    private static func date(of version: NsiteVersion) -> String {
        Date(timeIntervalSince1970: TimeInterval(version.createdAt)).formatted(date: .abbreviated, time: .shortened)
    }

    private static func tooFarAheadLine(_ old: NsiteVersion) -> String? {
        NsiteHostLogic.tooFarAhead(old, now: Int64(Date().timeIntervalSince1970))
            ? NsiteHostLogic.tooFarAheadLine(date: date(of: old)) : nil
    }

    /// The same for a site made on this Mac before, about to be added again.
    func tooFarAheadLine(name: String) -> String? {
        NsiteHostLogic.siteID(fromName: name).flatMap { book.removed[NsiteBook.key(account: account, d: $0)] }
            .flatMap(Self.tooFarAheadLine)
    }

    private static func paths(_ files: [(file: NsiteHostLogic.SiteFile, url: URL)]) -> [String: String] {
        Dictionary(files.map { ($0.file.path, $0.file.sha256) }, uniquingKeysWith: { a, _ in a })
    }

    func cancel() {
        if case .working = draft { return }
        preview?.stop(); preview = nil
        files = []
        updating = nil
        base = nil
        pickRun += 1
        draft = .none
    }

    /// Why a new site can't have this name, nil when it can.
    func nameProblem(_ name: String) -> String? {
        guard let d = NsiteHostLogic.siteID(fromName: name) else { return "Give it a name with letters or numbers." }
        return book.site(NsiteBook.key(account: account, d: d)) == nil ? nil : "You already have a site called \(d)."
    }

    // MARK: - Publish

    private enum PublishError: LocalizedError {
        case message(String)
        /// Published since the owner agreed to replace an earlier version.
        case newer(NsiteVersion)

        var errorDescription: String? {
            switch self {
            case .message(let m): return m
            case .newer: return "A newer version of this site turned up."
            }
        }
    }

    private static let unchangedLine = " Your site is unchanged."

    /// The owner's tap in the preview: saves the files that aren't in the
    /// Vault yet, asks for the one signature, then swaps the new version in.
    /// Until that signature is back the site runs on as it was.
    func publish(name: String) {
        guard case .previewing = draft, !files.isEmpty else { return }
        guard mayHost else { draft = .failed(NsiteHostLogic.needsRemoteSignerLine); return }
        let files = files, key = updating, base = base
        let lock = ModePostPublisher.lockAccount(configService: ConfigService.shared)
        preview?.stop(); preview = nil
        draft = .working("Getting ready…")
        signed = false
        Task {
            do {
                let done = try await publish(files, updating: key, over: base, name: name, lock: lock)
                draft = .none
                if key == nil { setOn(done, true) } else if let site = book.site(done), wanted.contains(done) { countFiles(site) }
            } catch PublishError.newer(let version) {
                // Not the version the owner agreed to replace: ask again, with the same files.
                self.base = version
                draft = .preparing
                showPreview(name: name, again: true)
                return
            } catch {
                draft = .failed(error.localizedDescription + (key == nil || signed ? "" : Self.unchangedLine))
            }
            self.files = []
            updating = nil
            self.base = nil
        }
    }

    /// Returns the site's key.
    private func publish(_ files: [(file: NsiteHostLogic.SiteFile, url: URL)], updating key: String?, over base: NsiteVersion?,
                         name: String, lock: PostingAccount.Lock) async throws -> String {
        let account = lock.hex.lowercased()
        guard !account.isEmpty else { throw NsiteManifestPublisher.Failure.accountChanged }
        let d: String, title: String
        var replaced: NsiteVersion?
        if let key {
            guard let site = book.site(key), site.account == account else {
                throw PublishError.message("This site belongs to another account. Switch to it, then update.")
            }
            (d, title) = (site.d, site.name)
            replaced = base ?? site.version
        } else {
            if let problem = nameProblem(name) { throw PublishError.message(problem) }
            d = NsiteHostLogic.siteID(fromName: name) ?? ""
            title = name.trimmingCharacters(in: .whitespacesAndNewlines)
            replaced = try await checkNew(d, account: account)
        }
        let site = key ?? NsiteBook.key(account: account, d: d)

        // Files with a hash the Vault already holds are not stored again.
        let held = await NsiteVault.held(Array(Set(files.map(\.file.sha256))))
        let toSave = files.filter { held[$0.file.sha256] == nil }
        let blossom = BlossomService(configService: ConfigService.shared, nostrService: NostrService.shared)
        for (i, f) in toSave.enumerated() {
            draft = .working("Saving \(i + 1) of \(toSave.count) files to your Vault…")
            let saved = await blossom.uploadToLocalWithRecovery(source: .file(f.url), sha256: f.file.sha256,
                                                                contentType: NsiteHostLogic.mimeType(forPath: f.file.path))
            guard saved != nil else { throw PublishError.message("Your Vault didn't take \(f.file.path).") }
        }

        // Last thing before the signature: a new site's name is still free, an
        // update still replaces the version named in the preview.
        if key == nil {
            replaced = try await checkName(d, account: account)
        } else if let agreed = replaced {
            draft = .working("Checking your relays…")
            if let newer = try await newest(d, account: account, over: agreed) { throw PublishError.newer(newer) }
        }

        let bytes = files.reduce(0) { $0 + $1.file.size }
        draft = .working("Waiting for your remote signer…")
        try await NsiteHostLogic.update(
            sign: {
                let event = try await NsiteManifestPublisher.publish(
                    kind: NsiteHostLogic.kind(forSite: d),
                    tags: NsiteHostLogic.manifestTags(files.map(\.file), d: d,
                                                      title: d.isEmpty && title == Self.rootName ? nil : title),
                    notBefore: replaced.map { $0.createdAt + 1 }, lock: lock)
                return NsiteVersion(id: event.id, createdAt: event.created_at, paths: NsiteHostLogic.pathMap(fromTags: event.tags))
            },
            save: { version in
                signed = true
                let saved = change { book in
                    if key == nil {
                        _ = book.add(account: account, d: d, name: title, version: version, bytes: bytes)
                    } else {
                        book.set(site, version: version, bytes: bytes)
                    }
                }
                guard saved, book.site(site)?.version == version else {
                    throw PublishError.message("The new version was signed and sent, but this Mac couldn't save it to your list of sites.")
                }
            },
            swap: { runner.swap(site, paths: $0.paths) })
        return site
    }

    /// Before a new site's files are saved: FIPS Node is there to serve it,
    /// and `checkName`.
    private func checkNew(_ d: String, account: String) async throws -> NsiteVersion? {
        draft = .working("Checking FIPS Node…")
        let state = await FipsNodeLink.shared.refresh()
        switch state {
        case .connected: break
        case .notYours: throw PublishError.message(Self.notLinkedLine(state))
        default: throw PublishError.message("FIPS Node isn't running or needs an update. Check it, then host again.")
        }
        return try await checkName(d, account: account)
    }

    /// A new site's name isn't one the account already uses somewhere else. A
    /// site made on this Mac before may come back over its last version, which
    /// is returned.
    private func checkName(_ d: String, account: String) async throws -> NsiteVersion? {
        draft = .working("Checking your relays…")
        let last = book.removed[NsiteBook.key(account: account, d: d)]
        if try await newest(d, account: account, over: last) != nil {
            throw PublishError.message(last == nil
                ? "Your account already has a site called \(d), made somewhere else. Pick another name."
                : "Your account has a newer version of \(d), published from another Mac or app. Pick another name.")
        }
        return last
    }

    /// The version signing now would replace besides `base`, nil when there is
    /// none. Asks this Mac's Vault and the account's relays, and throws when
    /// none of the relays the list goes to answered: replacing a site can't
    /// be undone, so nobody can confirm past that.
    private func newest(_ d: String, account: String, over base: NsiteVersion?) async throws -> NsiteVersion? {
        let config = config
        let kind = NsiteHostLogic.kind(forSite: d)
        let own = config.writeRelays(forAuthor: account)
        let lists = config.relayLists(for: config.broadcastAccount(forAuthor: account))
        let listLoaded = NsiteHostLogic.relayListLoaded(
            write: Set(lists.write.map(RelayMatrix.key)), updatedAt: lists.relayListUpdatedAt,
            starter: Set(HavenConfig.starterRelays.map(RelayMatrix.key)))
        async let vault = NsiteVault.manifests(account: account, kinds: [kind], from: [config.nostrURL])
        let lookup = await NostrService.shared.lookupNewestReplaceable(kind: kind, for: account, alsoAsk: own,
                                                                       dTag: d.isEmpty ? nil : d)
        var found = await vault.first { $0.d == d }?.version
        if let e = lookup.event {
            let there = NsiteVersion(id: e.id, createdAt: e.created_at, paths: NsiteHostLogic.pathMap(fromTags: e.tags))
            if found.map(there.isNewer(than:)) ?? true { found = there }
        }
        let vaults = config.desktopVaultWssURLs.flatMap { [$0, PulledInjection.url($0)?.absoluteString ?? $0] } + ["wss://" + config.sanitizedRelayURL]
        let settled = NsiteHostLogic.relaysSettled(
            listLoaded: listLoaded,
            publishedTo: Set(own.filter { !NostrService.isLoopbackRelay($0) }.map(RelayMatrix.key)),
            ownVaults: Set(vaults.map(RelayMatrix.key)),
            answeredBy: Set(lookup.answeredBy.map(RelayMatrix.key)))
        switch NsiteHostLogic.replaces(base: base, found: found, settled: settled) {
        case .nothingUnseen: return nil
        case .another(let version): return version
        case .unknown:
            throw PublishError.message(listLoaded ? "Couldn't reach your relays to check for other versions of this site. Try again."
                                                  : "Your relay list hasn't loaded yet. Check your relays in Settings, then try again.")
        }
    }
}
#endif
