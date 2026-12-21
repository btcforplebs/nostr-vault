#if os(macOS)
import AppKit
import Darwin
import Foundation

/// Hosts one nsite from this Mac at `http://<FIPS Node npub>.fips:8080/`.
///
/// The standard nsite (NIP-5A): Host puts every file into the Vault's own
/// Blossom store by sha256, signs a kind 15128 root-site manifest with the
/// account (the normal signer, never the node key) and sends it to the
/// account's relays. This Mac then serves its node's mesh address on :8080
/// from that manifest and those blobs. Nostr Vault is only a client of
/// FIPS Node: the node owns the address; NV binds it and asks the bridge to
/// `listen` on 8080 (fips-apple docs/BRIDGE_CONTRACT.md, the Mac gate).
@MainActor
final class NsiteHost: ObservableObject {
    static let shared = NsiteHost()

    enum Phase: Equatable {
        case idle
        case preparing
        /// Picked and previewing on loopback; nothing published.
        case previewing(previewURL: URL, fileCount: Int)
        case working(String)
        case hosting(link: String)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle

    private var siteRoot: URL?
    private var files: [(file: NsiteHostLogic.SiteFile, url: URL)] = []
    private var preview: NsiteServer?
    private var mesh: NsiteServer?
    private var manifest: [String: String] = [:]
    private var boundAddress: String?
    private var renew: Timer?

    nonisolated private static var workDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NsiteHost", isDirectory: true)
    }

    // MARK: - Pick and preview

    /// A folder with index.html at its root, or a .zip of one.
    func pick() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.folder, .zip]
        panel.allowsMultipleSelection = false
        panel.prompt = "Preview"
        panel.message = "Choose a site folder (index.html at the top) or a .zip of one."
        guard panel.runModal() == .OK, let picked = panel.url else { return }
        stopAll()
        phase = .preparing
        Task.detached {
            let result = Self.copyIn(picked)
            await MainActor.run { self.prepared(result) }
        }
    }

    /// The pick copied into the app's own folder (a zip unpacked), so what
    /// is previewed is exactly what gets hosted.
    nonisolated private static func copyIn(_ picked: URL) -> Result<(URL, [(file: NsiteHostLogic.SiteFile, url: URL)]), NsiteError> {
        let fm = FileManager.default
        let dest = workDir.appendingPathComponent("site", isDirectory: true)
        try? fm.removeItem(at: workDir)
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

    enum NsiteError: Error { case message(String) }

    private func prepared(_ result: Result<(URL, [(file: NsiteHostLogic.SiteFile, url: URL)]), NsiteError>) {
        switch result {
        case .failure(.message(let m)): phase = .failed(m)
        case .success(let (root, files)):
            siteRoot = root
            self.files = files
            // The preview runs the same manifest routing, from the picked files.
            let local = Dictionary(files.map { ($0.file.sha256, $0.url) }, uniquingKeysWith: { a, _ in a })
            let map = Dictionary(files.map { ($0.file.path, $0.file.sha256) }, uniquingKeysWith: { a, _ in a })
            do {
                preview = try NsiteServer(manifest: map, host: nil, port: 0,
                                          blob: { sha in local[sha] },
                                          onEvent: { [weak self] ev in
                    Task { @MainActor in
                        guard let self else { return }
                        switch ev {
                        case .ready(let port):
                            if let url = URL(string: "http://127.0.0.1:\(port)/") {
                                self.phase = .previewing(previewURL: url, fileCount: files.count)
                            }
                        case .failed(let m): self.phase = .failed("Preview couldn't start: \(m)")
                        }
                    }
                })
            } catch { phase = .failed("Preview couldn't start.") }
        }
    }

    func cancel() { stopAll(); phase = .idle }

    // MARK: - Host

    /// Host is on only for an account that signs with a remote signer.
    var mayHost: Bool { NsiteHostLogic.mayHost(signingMode: ConfigService.shared.config.activeSigningMode()) }

    func host() {
        guard !files.isEmpty else { return }
        guard mayHost else { phase = .failed(NsiteHostLogic.needsRemoteSignerLine); return }
        let files = self.files
        preview?.stop(); preview = nil
        phase = .working("Checking FIPS Node…")
        Task {
            // The node and its address come only from the checked link: a
            // signed hello by the pinned node, the address derived from its npub.
            let linked = await FipsNodeLink.shared.refresh()
            guard case let .connected(npub, address) = linked else {
                phase = .failed(Self.notLinkedLine(linked)); return
            }
            let node = (npub: npub, address: address)
            guard let link = NsiteHostLogic.link(nodeNpub: node.npub) else {
                phase = .failed("FIPS Node didn't give its address."); return
            }
            let config = ConfigService.shared
            let lock = ModePostPublisher.lockAccount(configService: config)
            let blossom = BlossomService(configService: config, nostrService: NostrService.shared)
            for (i, f) in files.enumerated() {
                phase = .working("Saving \(i + 1) of \(files.count) files to your Vault…")
                let saved = await blossom.uploadToLocalWithRecovery(source: .file(f.url), sha256: f.file.sha256,
                                                                    contentType: NsiteHostLogic.mimeType(forPath: f.file.path))
                guard saved != nil else { phase = .failed("Your Vault didn't take \(f.file.path)."); return }
            }
            phase = .working("Waiting for your remote signer…")
            let event: NostrEvent
            do {
                event = try await NsiteManifestPublisher.publish(
                    tags: NsiteHostLogic.manifestTags(files.map(\.file), title: nil), lock: lock)
            } catch {
                phase = .failed(error.localizedDescription); return
            }
            manifest = NsiteHostLogic.pathMap(fromTags: event.tags)
            serveMesh(address: node.address, link: link)
        }
    }

    /// Binds the node's mesh address on :8080 (the Mac gate wants the socket
    /// before the `listen`), then asks the bridge to let the mesh in.
    private func serveMesh(address: String, link: String) {
        mesh?.stop()
        boundAddress = address
        let port = config.relayPort
        do {
            mesh = try NsiteServer(manifest: manifest, host: address, port: NsiteHostLogic.meshPort,
                                   blob: { sha in await Self.vaultBlob(sha, relayPort: port) },
                                   onEvent: { [weak self] ev in
                Task { @MainActor in
                    guard let self else { return }
                    switch ev {
                    case .ready: await self.listen(link: link)
                    case .failed(let m): self.phase = .failed("Couldn't serve on the mesh address: \(m)")
                    }
                }
            })
        } catch { phase = .failed("Couldn't serve on the mesh address.") }
    }

    private var config: HavenConfig { ConfigService.shared.config }

    private func listen(link: String) async {
        let reply = await Self.ask(NsiteHostLogic.listenRequest("listen"))
        switch NsiteHostLogic.listenReply(reply, op: "listen") {
        case .ok:
            phase = .hosting(link: link)
            startRenewing(link: link)
        case .refused(let why):
            stopAll(); phase = .failed("FIPS Node refused port \(NsiteHostLogic.meshPort) (\(why)).")
        case .none:
            stopAll(); phase = .failed("FIPS Node didn't answer. Is it up to date (build 11 or later)?")
        }
    }

    /// The Mac keeps a listen 24 h; renewing every few minutes also notices
    /// a node restart that moved the address, and binds again.
    private func startRenewing(link: String) {
        renew?.invalidate()
        renew = Timer.scheduledTimer(withTimeInterval: 180, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, case .hosting = self.phase else { return }
                guard case let .connected(npub, address) = await FipsNodeLink.shared.refresh() else {
                    // Not the checked node any more: stop rather than serve a link it can't answer.
                    let why = Self.notLinkedLine(FipsNodeLink.shared.state)
                    self.stopHosting()
                    self.phase = .failed(why)
                    return
                }
                if address != self.boundAddress {
                    self.serveMesh(address: address, link: NsiteHostLogic.link(nodeNpub: npub) ?? link)
                } else {
                    await self.listen(link: link)
                }
            }
        }
    }

    func stopHosting() {
        let wasHosting = mesh != nil
        stopAll()
        phase = .idle
        if wasHosting {
            Task { _ = await Self.ask(NsiteHostLogic.listenRequest("unlisten")) }
        }
    }

    private func stopAll() {
        renew?.invalidate(); renew = nil
        preview?.stop(); preview = nil
        mesh?.stop(); mesh = nil
        boundAddress = nil
    }

    // MARK: - Node and vault

    /// One datagram to the node's bridge on 127.0.0.1:4240 and its reply
    /// (1 s; no reply means FIPS Node is not running).
    nonisolated private static func ask(_ request: String) async -> Data? {
        await Task.detached { () -> Data? in
            let s = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            guard s >= 0 else { return nil }
            defer { close(s) }
            var tv = timeval(tv_sec: 1, tv_usec: 0)
            setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            var to = sockaddr_in()
            to.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            to.sin_family = sa_family_t(AF_INET)
            to.sin_port = UInt16(4240).bigEndian
            to.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
            let out = Array(request.utf8)
            let sent = withUnsafePointer(to: &to) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(s, out, out.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard sent == out.count else { return nil }
            var buf = [UInt8](repeating: 0, count: 9216)
            let n = recv(s, &buf, buf.count, 0)
            return n > 0 ? Data(buf[0..<n]) : nil
        }.value
    }

    private static func notLinkedLine(_ s: FipsNodeLinkLogic.State) -> String {
        switch s {
        case .notYours: return "This isn't your FIPS Node. Check the FIPS Node section above."
        case .tooOld: return "Update FIPS Node, then host again."
        default: return "FIPS Node isn't running. Start it, then host again."
        }
    }

    /// A blob from the Vault's own Blossom store, by hash (GET by exact hash
    /// is open on the relay port; relay_blob_gate.go), as a file: downloaded
    /// once to disk (never into memory), kept only when it hashes to its
    /// name, then served from there.
    nonisolated private static func vaultBlob(_ sha: String, relayPort: Int) async -> URL? {
        let dir = workDir.appendingPathComponent("blobs", isDirectory: true)
        let dest = dir.appendingPathComponent(sha)
        if FileManager.default.fileExists(atPath: dest.path) { return dest }
        guard let url = URL(string: "http://127.0.0.1:\(relayPort)/\(sha)"),
              let (tmp, resp) = try? await URLSession.shared.download(from: url),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard NsiteHostLogic.sha256(ofFile: tmp) == sha else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.moveItem(at: tmp, to: dest)
        return FileManager.default.fileExists(atPath: dest.path) ? dest : nil
    }
}
#endif
