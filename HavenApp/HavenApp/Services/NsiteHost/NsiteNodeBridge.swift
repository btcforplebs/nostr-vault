#if os(macOS) || os(iOS)
import Darwin
import Foundation

/// This device's FIPS Node bridge on 127.0.0.1:4240, for hosting sites
/// (fips-apple docs/BRIDGE_CONTRACT.md: `status`, `listen`, `unlisten`). The
/// Mac's node opens only a port that is already served on its mesh address;
/// on iPhone any app may `listen` on 1024–16383. `status` is unsigned: only
/// the iPhone uses it here, the Mac goes by `FipsNodeLink`.
enum NsiteNodeBridge {
    /// One datagram and its reply (1 s; no reply means FIPS Node is not running).
    static func ask(_ request: String) async -> Data? {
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

    /// The node's npub and mesh address, nil when FIPS Node isn't running.
    static func status() async -> (npub: String, address: String, run: String?)? {
        NsiteHostLogic.node(fromStatusReply: await ask(NsiteHostLogic.statusRequest))
    }

    static func listen(_ port: UInt16) async -> NsiteHostLogic.ListenReply {
        NsiteHostLogic.listenReply(await ask(NsiteHostLogic.listenRequest("listen", port: port)), op: "listen", port: port)
    }

    static func unlisten(_ port: UInt16) async {
        _ = await ask(NsiteHostLogic.listenRequest("unlisten", port: port))
    }
}

/// Site files in this device's own Vault, by hash.
enum NsiteVault {
    /// The Vault's own Blossom store: where it answers, and a session that
    /// takes its certificate on iPhone.
    @MainActor
    private static func store() async -> (base: String, session: URLSession) {
        let blossom = BlossomService(configService: ConfigService.shared, nostrService: NostrService.shared)
        return (await blossom.localBlossomURL(), blossom.localhostSession)
    }

    /// A blob as a file in `dir`: downloaded once to disk (never into
    /// memory), kept only when it hashes to its name, then served from there.
    static func blob(_ sha: String, cachedIn dir: URL) async -> URL? {
        let dest = dir.appendingPathComponent(sha)
        if FileManager.default.fileExists(atPath: dest.path) { return dest }
        let (base, session) = await store()
        guard let url = URL(string: "\(base)/\(sha)"),
              let (tmp, resp) = try? await session.download(from: url) else { return nil }
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard (resp as? HTTPURLResponse)?.statusCode == 200, NsiteHostLogic.sha256(ofFile: tmp) == sha else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.moveItem(at: tmp, to: dest)
        return FileManager.default.fileExists(atPath: dest.path) ? dest : nil
    }

    /// Which of `blobs` the Vault holds, with their sizes (HEAD by hash).
    static func held(_ blobs: [String]) async -> [String: Int] {
        let (base, session) = await store()
        var out: [String: Int] = [:]
        for sha in blobs {
            guard let url = URL(string: "\(base)/\(sha)") else { continue }
            var req = URLRequest(url: url)
            req.httpMethod = "HEAD"
            req.timeoutInterval = 5
            if let (_, resp) = try? await session.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200 {
                out[sha] = max(0, Int(resp.expectedContentLength))
            }
        }
        return out
    }

    /// Drops this app's working copies of files no listed site uses. The
    /// Vault's own files are never touched.
    static func prune(_ dir: URL, keeping sites: [NsiteSite]) {
        let keep = Set(sites.flatMap { $0.version.paths.values })
        for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where !keep.contains(name) {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    /// The account's own delete requests for these sites, from this device's
    /// Vault: by address, and by the id of each version known here.
    @MainActor
    static func deletes(account: String, sites: [(d: String, id: String)]) async -> NsiteDeletes {
        var out = NsiteDeletes()
        guard !sites.isEmpty else { return out }
        let vault = [ConfigService.shared.config.nostrURL]
        let filters: [[String: Any]] = [
            ["kinds": [NsiteDeletes.kind], "authors": [account], "#a": sites.map { NsiteDeletes.address(account: account, d: $0.d) }],
            ["kinds": [NsiteDeletes.kind], "authors": [account], "#e": sites.map(\.id)],
        ]
        for filter in filters {
            for e in await NostrService.shared.fetchEvents(filter: filter, from: vault, includeLoopback: true) {
                out.add(kind: e.kind, pubkey: e.pubkey, createdAt: e.created_at, tags: e.tags, account: account)
            }
        }
        return out
    }

    /// The account's sites as signed, newest version of each, from `relays`.
    @MainActor
    static func manifests(account: String, kinds: [Int], from relays: [String]) async -> [NsiteHostLogic.Manifest] {
        let found = await NostrService.shared.fetchEvents(
            filter: ["kinds": kinds, "authors": [account], "limit": 200], from: relays, includeLoopback: true)
        return NsiteHostLogic.newest(found.filter { $0.pubkey == account }.compactMap {
            NsiteHostLogic.manifest(id: $0.id, kind: $0.kind, createdAt: $0.created_at, tags: $0.tags)
        })
    }
}
#endif
