import Foundation
import CryptoKit

/// The pure parts of hosting an nsite (NIP-5A: a folder of static files with
/// index.html at the root) from this Mac over the FIPS mesh. Unit-tested in
/// MediaLogicTests. The site is a standard nsite: every file a blob in the
/// Vault's own Blossom store, a kind 15128 manifest signed by the account
/// mapping paths to hashes, and this Mac's server resolving each request
/// through that manifest, as any nsite gateway does (`NsiteServer`).
enum NsiteHostLogic {
    /// The root site's port, inside the bridge contract's app range
    /// (1024–16383; Logen 2026-12-20: fit the protocol, no reserved port), so
    /// the link names it. It was the only port before there were several sites.
    static let rootPort: UInt16 = 8080
    /// Named sites count up from here (Logen 2026-12-22), one port each, so a
    /// browser keeps one site from reading another's data.
    static let namedPorts: ClosedRange<UInt16> = 12001...16383
    /// Sites on at once: the bridge gives one app 8 ports (BRIDGE_CONTRACT.md
    /// "listen"), and Nostr Vault's own mesh port takes one on the iPhone.
    static let maxOn = 7
    static let maxOnLine = "\(maxOn) sites can be on at once. Turn one off first."

    /// The link to give out: the FIPS Node's own key, never the account npub,
    /// and http (the mesh carries the encryption).
    static func link(nodeNpub: String, port: UInt16) -> String? {
        guard nodeNpub.hasPrefix("npub1"), nodeNpub.count > 10,
              nodeNpub.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
        return "http://\(nodeNpub.lowercased()).fips:\(port)/"
    }

    // MARK: - The node's bridge (fips-apple docs/BRIDGE_CONTRACT.md)

    static let statusRequest = #"{"v":1,"op":"status","app":"Nostr Vault"}"#

    static func listenRequest(_ op: String, port: UInt16) -> String {
        #"{"v":1,"op":"\#(op)","port":\#(port),"app":"Nostr Vault"}"#
    }

    enum ListenReply: Equatable {
        case ok
        case refused(String)
        /// No reply: FIPS Node is not running, or too old.
        case none
    }

    static func listenReply(_ data: Data?, op: String, port: UInt16) -> ListenReply {
        guard let data, let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              o["op"] as? String == op else { return .none }
        if let error = o["error"] as? String {
            return .refused([error, o["message"] as? String].compactMap { $0 }.joined(separator: ": "))
        }
        return o["port"] as? Int == Int(port) && o["ok"] != nil ? .ok : .none
    }

    /// The node's `npub` and mesh `address` from a bridge `status` reply. Nil
    /// unless the address is the one that npub gives: a site would be served
    /// on one and linked by the other.
    static func node(fromStatusReply data: Data?) -> (npub: String, address: String, run: String?)? {
        guard let data, let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              o["op"] as? String == "status", o["ok"] != nil,
              let npub = o["npub"] as? String, let address = o["address"] as? String,
              FipsNodeRouteLogic.fipsAddress(npub: npub) == address.lowercased() else { return nil }
        return (npub, address, o["run_id"] as? String)
    }

    /// A picked folder is a site when it has index.html at the root. A zip
    /// that unpacked to one folder holding index.html counts as that folder.
    static func siteRoot(in folder: URL, fileManager fm: FileManager = .default) -> URL? {
        if fm.fileExists(atPath: folder.appendingPathComponent("index.html").path) { return folder }
        let kids = ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
            .filter { !$0.lastPathComponent.hasPrefix(".") && $0.lastPathComponent != "__MACOSX" }
        if kids.count == 1, (try? kids[0].resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
           fm.fileExists(atPath: kids[0].appendingPathComponent("index.html").path) {
            return kids[0]
        }
        return nil
    }

    // MARK: - Who may host

    /// Only an account that signs with a remote signer (NIP-46 bunker, such
    /// as Meshign) hosts a site; an nsec stored in the app never does. No
    /// setting changes this (Logen 2026-12-20).
    static func mayHost(signingMode: String) -> Bool { signingMode == "nip46" }

    static let needsRemoteSignerLine = "To host a site, sign in with a remote signer."

    // MARK: - The manifest (NIP-5A root site)

    /// NIP-5A root site manifest: one replaceable event per account, no `d`
    /// tag, one `path` tag per file (the kind nsyte emits; nsite-cli's
    /// per-path 34128 events are the old draft).
    static let rootSiteKind = 15128
    /// NIP-5A named site: one addressable event per `d`.
    static let namedSiteKind = 35128

    static func kind(forSite d: String) -> Int { d.isEmpty ? rootSiteKind : namedSiteKind }

    /// The `d` tag for a name someone typed: "My Blog" is `my-blog`. NIP-5A
    /// allows `^[a-z0-9-]{1,13}$` with no `-` at the end. Nil when nothing
    /// usable is left.
    static func siteID(fromName name: String) -> String? {
        let plain = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        var out = ""
        for c in plain.lowercased() {
            if c.isASCII, c.isLetter || c.isNumber { out.append(c) } else if !out.isEmpty, out.last != "-" { out.append("-") }
        }
        out = String(out.prefix(13))
        while out.last == "-" { out.removeLast() }
        return out.isEmpty ? nil : out
    }

    struct SiteFile: Equatable {
        /// Absolute path, `/index.html`.
        var path: String
        var sha256: String
        var size: Int
    }

    /// NIP-5A aggregate hash: sha256 of the sorted `<sha256> <path>\n` lines.
    static func aggregateHash(_ files: [SiteFile]) -> String {
        let text = files.map { "\($0.sha256) \($0.path)\n" }.sorted().joined()
        return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The manifest's tags: `path` per file (sorted, so a re-host of the same
    /// folder signs the same tags), the aggregate `x`, and the client. A named
    /// site starts with its `d`; the root site (`d` empty) must not have one.
    static func manifestTags(_ files: [SiteFile], d: String, title: String?) -> [[String]] {
        var tags = d.isEmpty ? [] : [["d", d]]
        tags += files.sorted { $0.path < $1.path }.map { ["path", $0.path, $0.sha256] }
        tags.append(["x", aggregateHash(files), "aggregate"])
        if let title, !title.isEmpty { tags.append(["title", title]) }
        tags.append(["client", "Nostr Vault"])
        return tags
    }

    /// Path to sha256 from a manifest's tags. Malformed tags are skipped.
    static func pathMap(fromTags tags: [[String]]) -> [String: String] {
        var out: [String: String] = [:]
        for t in tags where t.count >= 3 && t[0] == "path" && t[1].hasPrefix("/") {
            let sha = t[2].lowercased()
            if sha.count == 64, sha.allSatisfy(\.isHexDigit) { out[t[1]] = sha }
        }
        return out
    }

    /// One signed manifest as hosting reads it.
    struct Manifest: Equatable {
        /// Empty for the root site.
        var d: String
        var title: String?
        var version: NsiteVersion
    }

    /// Nil when the event is not a site: another kind, a root with a `d`, a
    /// named site without one, or no files.
    static func manifest(id: String, kind: Int, createdAt: Int64, tags: [[String]]) -> Manifest? {
        let d = tags.first { $0.first == "d" }.map { $0.count > 1 ? $0[1] : "" }
        switch kind {
        case rootSiteKind: guard d == nil else { return nil }
        case namedSiteKind: guard let d, !d.isEmpty else { return nil }
        default: return nil
        }
        let paths = pathMap(fromTags: tags)
        guard !paths.isEmpty else { return nil }
        let title = tags.first { $0.first == "title" && $0.count > 1 && !$0[1].isEmpty }?[1]
        return Manifest(d: d ?? "", title: title, version: NsiteVersion(id: id, createdAt: createdAt, paths: paths))
    }

    /// The newest manifest of each site, the root first, then by `d`, so the
    /// iPhone hands out ports in a steady order.
    static func newest(_ all: [Manifest]) -> [Manifest] {
        var best: [String: Manifest] = [:]
        for m in all {
            if let have = best[m.d], !m.version.isNewer(than: have.version) { continue }
            best[m.d] = m
        }
        return best.values.sorted { $0.d < $1.d }
    }

    /// The distinct blobs a manifest needs, sorted (two paths may share one).
    static func blobs(of manifest: [String: String]) -> [String] {
        Array(Set(manifest.values)).sorted()
    }

    /// The phone's line under its site: how many of the site's files this
    /// phone's Vault holds. A missing one answers 404 until it syncs.
    static func phoneFilesLine(onPhone: Int, total: Int) -> String {
        if total == 0 { return "Your site has no files." }
        if onPhone >= total { return total == 1 ? "Its 1 file is on this phone." : "All \(total) of its files are on this phone." }
        return "\(onPhone) of \(total) files are on this phone. The rest show as not found until they sync."
    }

    /// Under a site's name: "9 files, 1.2 MB, updated Dec 22, 2026".
    static func detailLine(_ site: NsiteSite, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        let n = site.version.paths.count
        var parts = ["\(n) file\(n == 1 ? "" : "s")"]
        if site.bytes > 0 { parts.append(ByteCountFormatter.string(fromByteCount: Int64(site.bytes), countStyle: .file)) }
        var style = Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale)
        style.timeZone = timeZone
        parts.append("updated " + Date(timeIntervalSince1970: TimeInterval(site.version.createdAt)).formatted(style))
        return parts.joined(separator: ", ")
    }

    /// The iPhone's line while a newer version waits for its files.
    static func comingLine(here: Int, total: Int) -> String {
        "A new version is on its way: \(here) of \(total) files are here. This one stays up until then."
    }

    /// Every file under `root` as a site path, hashed. Hidden files are left
    /// out (`.git`, `.DS_Store`), `.well-known` stays.
    static func scan(root: URL, fileManager fm: FileManager = .default) -> [(file: SiteFile, url: URL)] {
        let base = root.resolvingSymlinksInPath().standardizedFileURL
        guard let walker = fm.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey],
                                         options: []) else { return [] }
        var out: [(SiteFile, URL)] = []
        for case let url as URL in walker {
            let name = url.lastPathComponent
            let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey])
            // skipDescendants only on a directory: after a file it skips the
            // rest of whichever directory came last.
            if (name.hasPrefix(".") && name != ".well-known") || name == "__MACOSX" {
                if v?.isDirectory == true { walker.skipDescendants() }
                continue
            }
            guard v?.isRegularFile == true else { continue }
            let full = url.resolvingSymlinksInPath().standardizedFileURL.path
            guard full.hasPrefix(base.path + "/"), let sha = sha256(ofFile: url) else { continue }
            let rel = String(full.dropFirst(base.path.count))
            out.append((SiteFile(path: rel, sha256: sha, size: v?.fileSize ?? 0), url))
        }
        return out.sorted { $0.0.path < $1.0.path }
    }

    static func sha256(ofFile url: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var hasher = SHA256()
        while let chunk = try? h.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - An update

    /// What an update does to the site, by path.
    struct Changes: Equatable {
        var changed = 0, new = 0, removed = 0

        init(from old: [String: String], to next: [String: String]) {
            for (path, sha) in next {
                if let was = old[path] { if was != sha { changed += 1 } } else { new += 1 }
            }
            removed = old.keys.filter { next[$0] == nil }.count
        }

        var isEmpty: Bool { changed + new + removed == 0 }

        /// "3 changed, 1 new, 2 removed"
        var line: String {
            let parts = [(changed, "changed"), (new, "new"), (removed, "removed")].filter { $0.0 > 0 }
            return parts.isEmpty ? "Nothing changed." : parts.map { "\($0.0) \($0.1)" }.joined(separator: ", ")
        }
    }

    /// The only order an update runs in: sign, save, swap. A declined or
    /// failed signature throws before anything is saved or served, so the old
    /// version stays up untouched. A failed save doesn't hold the swap back
    /// (the new version is already published); its error comes after.
    @MainActor
    static func update(sign: @MainActor () async throws -> NsiteVersion,
                       save: @MainActor (NsiteVersion) throws -> Void,
                       swap: @MainActor (NsiteVersion) -> Void) async throws {
        let version = try await sign()
        defer { swap(version) }
        try save(version)
    }

    /// Whether signing now would replace a version its owner hasn't seen.
    enum Replaces: Equatable {
        case nothingUnseen
        /// This version, published somewhere else, or signed here and not
        /// saved. An update may replace it once its owner has seen it.
        case another(NsiteVersion)
        /// None of the relays that would replace it answered, so nobody can say.
        case unknown
    }

    /// `base` is the version its owner agreed to replace: the last one signed
    /// here, or the one named in the preview; nil for a site never made here.
    /// `found` is the newest one seen; `settled` from `relaysSettled`. Unless
    /// settled an update is `.unknown` even with a newer version found, so
    /// there is nothing to confirm: a still newer one may be out of reach.
    static func replaces(base: NsiteVersion?, found: NsiteVersion?, settled: Bool) -> Replaces {
        guard let base else { return found.map(Replaces.another) ?? (settled ? .nothingUnseen : .unknown) }
        guard settled else { return .unknown }
        return found.flatMap { $0.isNewer(than: base) ? .another($0) : nil } ?? .nothingUnseen
    }

    /// The preview's line when an update replaces a version not signed or not
    /// saved here. `again`: it turned up after the owner had already agreed
    /// to replace an earlier one.
    static func replaceLine(date: String, again: Bool) -> String {
        (again ? "Another version turned up just now. " : "")
            + "This replaces the version from \(date), which isn't the one on this Mac."
    }

    /// The Vault refuses events dated further ahead than this
    /// (haven-go/future_events.go, `maxFutureSkew`).
    static let vaultSkew: Int64 = 10 * 60

    /// Whether the Vault, and probably other relays, would refuse a version
    /// dated after `old`.
    static func tooFarAhead(_ old: NsiteVersion, now: Int64) -> Bool {
        old.createdAt >= now + vaultSkew
    }

    static func tooFarAheadLine(date: String) -> String {
        "The old version is dated \(date). Relays will probably refuse a new one until then and keep the old one. This Mac will serve the new one."
    }

    /// Whether an account's write list (as `RelayMatrix.key`) is its own. The
    /// owner's starts out as the starter relays, so those count only once a
    /// list was taken over or published (`updatedAt`).
    static func relayListLoaded(write: Set<String>, updatedAt: Int64?, starter: Set<String>) -> Bool {
        !write.isEmpty && (updatedAt != nil || write != starter)
    }

    /// Whether "none found" can be believed: at least one of the outside
    /// relays the file list is published to finished answering (relays as
    /// `RelayMatrix.key`). The account's own Vaults don't count while there
    /// are others, as they may never have been sent the other version. With
    /// no outside relay nothing outside is replaced, and this device's Vault,
    /// asked apart, is enough. A relay list that hasn't loaded says nothing.
    static func relaysSettled(listLoaded: Bool, publishedTo outside: Set<String>, ownVaults: Set<String>,
                              answeredBy: Set<String>) -> Bool {
        guard listLoaded else { return false }
        let others = outside.subtracting(ownVaults)
        let asked = others.isEmpty ? outside : others
        return asked.isEmpty || !asked.isDisjoint(with: answeredBy)
    }

    /// The version an iPhone serves: the newest one only once every file of
    /// it is on the phone, until then the one it has.
    static func phoneVersion(serving: NsiteVersion, newest: NsiteVersion, held: Set<String>) -> NsiteVersion {
        guard newest.isNewer(than: serving), blobs(of: newest.paths).allSatisfy(held.contains) else { return serving }
        return newest
    }

    // MARK: - Requests

    struct Request: Equatable {
        var method: String
        var path: String
    }

    /// The request line of an HTTP/1.x head, nil when it is not one.
    static func parse(head: Data) -> Request? {
        guard let text = String(data: head, encoding: .utf8),
              let line = text.split(separator: "\r\n", omittingEmptySubsequences: false).first else { return nil }
        let parts = line.split(separator: " ")
        guard parts.count == 3, parts[2].hasPrefix("HTTP/1.") else { return nil }
        return Request(method: String(parts[0]), path: String(parts[1]))
    }

    /// The manifest paths to try for a request target, in order, as a NIP-5A
    /// gateway does: `/` and `/dir/` are `index.html`; `/about` also tries
    /// `/about/index.html` and `/about.html`. Empty when the target is bad.
    static func candidates(for target: String) -> [String] {
        var path = target
        if let cut = path.firstIndex(where: { $0 == "?" || $0 == "#" }) { path = String(path[..<cut]) }
        guard path.hasPrefix("/"), let decoded = path.removingPercentEncoding,
              !decoded.contains("\0"), !decoded.contains("\\") else { return [] }
        let segments = decoded.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !segments.contains(where: { $0 == ".." || $0 == "." }) else { return [] }
        let joined = "/" + segments.joined(separator: "/")
        if segments.isEmpty || decoded.hasSuffix("/") {
            return [segments.isEmpty ? "/index.html" : joined + "/index.html"]
        }
        var out = [joined]
        if (segments.last ?? "").contains(".") == false {
            out += [joined + "/index.html", joined + ".html"]
        }
        return out
    }

    /// NIP-5A: a missing path is answered with the site's own /404.html.
    static let notFoundPath = "/404.html"

    /// What a request gets, before any blob is read.
    enum Route: Equatable {
        /// 200 (or 404 with the site's own 404 page) with this blob.
        case blob(sha256: String, status: Int, contentType: String, withBody: Bool)
        case plain(status: Int, reason: String, text: String, withBody: Bool)
    }

    static func route(_ head: Data, manifest: [String: String]) -> Route {
        guard let req = parse(head: head) else {
            return .plain(status: 400, reason: "Bad Request", text: "Bad request\n", withBody: true)
        }
        guard req.method == "GET" || req.method == "HEAD" else {
            return .plain(status: 405, reason: "Method Not Allowed", text: "Only GET\n", withBody: true)
        }
        let withBody = req.method == "GET"
        for path in candidates(for: req.path) {
            if let sha = manifest[path] {
                return .blob(sha256: sha, status: 200, contentType: mimeType(forPath: path), withBody: withBody)
            }
        }
        if let sha = manifest[notFoundPath] {
            return .blob(sha256: sha, status: 404, contentType: mimeType(forPath: notFoundPath), withBody: withBody)
        }
        return .plain(status: 404, reason: "Not Found", text: "Not found\n", withBody: withBody)
    }

    static func reason(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 404: return "Not Found"
        case 502: return "Bad Gateway"
        default: return "Error"
        }
    }

    static func mimeType(forPath path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "html", "htm": return "text/html; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "js", "mjs": return "text/javascript; charset=utf-8"
        case "json", "map": return "application/json"
        case "webmanifest": return "application/manifest+json"
        case "txt", "md": return "text/plain; charset=utf-8"
        case "xml": return "application/xml"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "avif": return "image/avif"
        case "ico": return "image/x-icon"
        case "woff": return "font/woff"
        case "woff2": return "font/woff2"
        case "ttf": return "font/ttf"
        case "otf": return "font/otf"
        case "mp4": return "video/mp4"
        case "webm": return "video/webm"
        case "mp3": return "audio/mpeg"
        case "ogg": return "audio/ogg"
        case "wav": return "audio/wav"
        case "pdf": return "application/pdf"
        case "wasm": return "application/wasm"
        default: return "application/octet-stream"
        }
    }

    /// A reply head. One request per connection, then close.
    static func head(status: Int, reason: String, contentType: String, contentLength: Int) -> Data {
        var head = "HTTP/1.1 \(status) \(reason)\r\n"
        head += "Content-Type: \(contentType)\r\n"
        head += "Content-Length: \(contentLength)\r\n"
        head += "Cache-Control: no-cache\r\n"
        head += "X-Content-Type-Options: nosniff\r\n"
        head += "Connection: close\r\n\r\n"
        return Data(head.utf8)
    }

    /// A whole small reply: head plus body (no body for HEAD).
    static func response(status: Int, reason: String, contentType: String,
                         body: Data, includeBody: Bool) -> Data {
        var out = head(status: status, reason: reason, contentType: contentType, contentLength: body.count)
        if includeBody { out.append(body) }
        return out
    }
}

/// One signed version of a site: its manifest event and the files it names.
struct NsiteVersion: Codable, Equatable {
    var id: String
    var createdAt: Int64
    var paths: [String: String]

    /// NIP-01's order for replaceable events: later wins, then the lower id.
    func isNewer(than other: NsiteVersion) -> Bool {
        createdAt != other.createdAt ? createdAt > other.createdAt : id < other.id
    }
}

/// One site this device hosts, as saved.
struct NsiteSite: Codable, Equatable, Identifiable {
    /// The account that signs it, hex.
    var account: String
    /// The `d` tag; empty for the root site. Never changes, nor does `port`.
    var d: String
    var name: String
    var port: UInt16
    /// The owner's switch. After a relaunch it starts the site again only
    /// with `NsiteBook.startWithApp`.
    var on: Bool
    var version: NsiteVersion
    /// All its files together, 0 when not known.
    var bytes: Int

    var key: String { NsiteBook.key(account: account, d: d) }
    var id: String { key }
}

/// Every site this device hosts, with its port and switch (saved as JSON by
/// `NsiteBookFile`).
struct NsiteBook: Codable, Equatable {
    private(set) var sites: [NsiteSite] = []
    /// Which site each port was given to. Entries are never taken out, also
    /// not when a site is removed: an old link must never open another site.
    private(set) var ports: [String: UInt16] = [:]
    /// The last version of each site taken off the list: a root site isn't
    /// brought back by the Vault's copy, and a site added again only replaces
    /// what was signed here.
    private(set) var removed: [String: NsiteVersion] = [:]
    /// "Start my sites when Nostr Vault opens".
    private(set) var startWithApp = false
    /// Of `removed`, the sites deleted everywhere: their file list is gone,
    /// so there is nothing to put back. Older files decode it as nil.
    private(set) var deleted: [String]?

    static func key(account: String, d: String) -> String { "\(account):\(d)" }

    func site(_ key: String) -> NsiteSite? { sites.first { $0.key == key } }

    /// The site's port for good: the one it had before, else 8080 for the
    /// first root site, else the next number no site has ever had.
    private mutating func givePort(_ key: String, root: Bool) -> UInt16? {
        if let had = ports[key] { return had }
        let port: UInt16
        if root, !ports.values.contains(NsiteHostLogic.rootPort) {
            port = NsiteHostLogic.rootPort
        } else {
            let range = NsiteHostLogic.namedPorts
            let top = ports.values.filter(range.contains).max()
            guard top != range.upperBound else { return nil }
            port = top.map { $0 + 1 } ?? range.lowerBound
        }
        ports[key] = port
        return port
    }

    /// Adds a site, off. Nil when it is already listed or no port is left.
    @discardableResult
    mutating func add(account: String, d: String, name: String, version: NsiteVersion, bytes: Int) -> NsiteSite? {
        let key = Self.key(account: account, d: d)
        guard site(key) == nil, let port = givePort(key, root: d.isEmpty) else { return nil }
        let new = NsiteSite(account: account, d: d, name: name, port: port, on: false, version: version, bytes: bytes)
        sites.append(new)
        removed[key] = nil
        deleted?.removeAll { $0 == key }
        return new
    }

    /// Turning it on starts from what is on now (`running`): a switch left on
    /// in an earlier run, shown as off since, must not come up by surprise.
    mutating func setStartWithApp(_ start: Bool, running: Set<String>) {
        startWithApp = start
        guard start else { return }
        for i in sites.indices { sites[i].on = running.contains(sites[i].key) }
    }

    mutating func rename(_ key: String, to name: String) { edit(key) { $0.name = name } }
    mutating func set(_ key: String, on: Bool) { edit(key) { $0.on = on } }
    mutating func set(_ key: String, version: NsiteVersion, bytes: Int) {
        edit(key) { $0.version = version; $0.bytes = bytes }
    }

    private mutating func edit(_ key: String, _ change: (inout NsiteSite) -> Void) {
        guard let i = sites.firstIndex(where: { $0.key == key }) else { return }
        change(&sites[i])
    }

    /// Off the list. Its port stays its own, its files stay in the Vault.
    mutating func remove(_ key: String) {
        guard let site = site(key) else { return }
        sites.removeAll { $0.key == key }
        removed[key] = site.version
    }

    /// Off the list, and deleted on every device.
    mutating func delete(_ key: String) {
        guard site(key) != nil else { return }
        remove(key)
        deleted = (deleted ?? []).filter { $0 != key } + [key]
    }

    /// Taken off this device's list only: it can come back from the Vault.
    func canPutBack(_ key: String) -> Bool { removed[key] != nil && deleted?.contains(key) != true }

    mutating func allowRoot(_ key: String) { removed[key] = nil }

    /// The sites to start as the app opens: none unless the owner asked.
    var toStart: [NsiteSite] { startWithApp ? Array(sites.filter(\.on).prefix(NsiteHostLogic.maxOn)) : [] }
}

/// The book on disk. A file that is there but can't be read is never written
/// over: that would hand its ports out again.
struct NsiteBookFile {
    enum Failure: Error { case unreadable }
    let url: URL

    func load() throws -> NsiteBook {
        guard FileManager.default.fileExists(atPath: url.path) else { return NsiteBook() }
        guard let data = try? Data(contentsOf: url),
              let book = try? JSONDecoder().decode(NsiteBook.self, from: data) else { throw Failure.unreadable }
        return book
    }

    func save(_ book: NsiteBook) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(book).write(to: url, options: .atomic)
    }

    static let unreadableLine = "Nostr Vault can't read its saved list of sites, so hosting is off."
    static let notSavedLine = "Nostr Vault couldn't save this change to your list of sites."
}
