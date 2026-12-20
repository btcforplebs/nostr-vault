import Foundation
import CryptoKit

/// The pure parts of hosting an nsite (NIP-5A: a folder of static files with
/// index.html at the root) from this Mac over the FIPS mesh. Unit-tested in
/// MediaLogicTests. The site is a standard nsite: every file a blob in the
/// Vault's own Blossom store, a kind 15128 manifest signed by the account
/// mapping paths to hashes, and this Mac's server resolving each request
/// through that manifest, as any nsite gateway does (`NsiteServer`).
enum NsiteHostLogic {
    /// The port the site is served on, inside the bridge contract's app
    /// range (1024–16383; Logen 2026-12-20: fit the protocol, no reserved
    /// port), so the link names it.
    static let meshPort: UInt16 = 8080

    /// The link to give out: the FIPS Node's own key, never the account npub,
    /// and http (the mesh carries the encryption).
    static func link(nodeNpub: String) -> String? {
        guard nodeNpub.hasPrefix("npub1"), nodeNpub.count > 10,
              nodeNpub.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
        return "http://\(nodeNpub.lowercased()).fips:\(meshPort)/"
    }

    // MARK: - The node's bridge (fips-apple docs/BRIDGE_CONTRACT.md)

    static let statusRequest = #"{"v":1,"op":"status","app":"Nostr Vault"}"#

    static func listenRequest(_ op: String) -> String {
        #"{"v":1,"op":"\#(op)","port":\#(meshPort),"app":"Nostr Vault"}"#
    }

    enum ListenReply: Equatable {
        case ok
        case refused(String)
        /// No reply: FIPS Node is not running, or too old.
        case none
    }

    static func listenReply(_ data: Data?, op: String) -> ListenReply {
        guard let data, let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              o["op"] as? String == op else { return .none }
        if let error = o["error"] as? String {
            return .refused([error, o["message"] as? String].compactMap { $0 }.joined(separator: ": "))
        }
        return o["port"] as? Int == Int(meshPort) && o["ok"] != nil ? .ok : .none
    }

    /// The node's `npub` and mesh `address` from a bridge `status` reply.
    static func node(fromStatusReply data: Data?) -> (npub: String, address: String, run: String?)? {
        guard let data, let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              o["op"] as? String == "status", o["ok"] != nil,
              let npub = o["npub"] as? String, let address = o["address"] as? String,
              address.lowercased().hasPrefix("fd") else { return nil }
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
    /// folder signs the same tags), the aggregate `x`, and the client.
    static func manifestTags(_ files: [SiteFile], title: String?) -> [[String]] {
        var tags = files.sorted { $0.path < $1.path }.map { ["path", $0.path, $0.sha256] }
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
