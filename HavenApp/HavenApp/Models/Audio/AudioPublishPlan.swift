import Foundation

/// One audio file, published: where it is and what it is. Every event that
/// points at it (an F4 episode, a 36787 song) carries one `audio`/`fallback`
/// per server plus a NIP-92 `imeta`, so a dead server has fallbacks
/// (F4 design §1a).
struct PublishedAudio: Equatable, Sendable {
    /// Public https URLs, the first upload first.
    var urls: [String]
    var mime: String
    var sha256: String
    var size: Int64
    /// Seconds, when known.
    var duration: Int?

    var primary: String? { urls.first }
    var fallbacks: [String] { Array(urls.dropFirst()) }

    /// NIP-92 `imeta` with one `fallback` per mirror.
    var imeta: [String] {
        guard let primary else { return [] }
        var t = ["imeta", "url \(primary)", "m \(mime)", "x \(sha256)", "size \(size)"]
        if let duration { t.append("duration \(duration)") }
        for f in fallbacks { t.append("fallback \(f)") }
        return t
    }
}

/// The pure rules of "publish audio" (F4 design §1a): which servers, in
/// what order, what each one's row says, and when the event may go out.
/// The network half is `AudioPublishService`. Android twin
/// `service/audio/AudioPublishPlan.kt`.
enum AudioPublishPlan {
    /// The Vault keeps blobs up to this size (`haven-go/blob_spool.go`).
    static let vaultCap: Int64 = 256 * 1024 * 1024

    /// Public servers to upload to, in the owner's order, once each. Mesh
    /// (`fipsmesh://`), `.fips`, LAN and loopback addresses are not public
    /// URLs and never go in an event.
    static func publicServers(_ servers: [String]) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for raw in servers {
            let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard let u = URL(string: s), u.scheme?.lowercased() == "https",
                  let host = u.host?.lowercased(), isPublicHost(host) else { continue }
            let key = s.lowercased()
            if seen.insert(key).inserted { out.append(s) }
        }
        return out
    }

    static func isPublicHost(_ host: String) -> Bool {
        if host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".fips") || host.hasSuffix(".lan")
            || host.hasSuffix(".internal") || host.hasSuffix(".home.arpa") { return false }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        if parts.count == 4 {
            // IPv4 private, loopback, link-local and CGNAT (Tailscale) ranges.
            switch (parts[0], parts[1]) {
            case (10, _), (127, _), (169, 254), (192, 168): return false
            case (172, 16...31), (100, 64...127): return false
            default: return true
            }
        }
        return host.contains(".") && !host.contains(":")
    }

    /// A row on the upload screen, one per server.
    enum Status: Equatable {
        case waiting
        case sending
        case done(String)
        case failed(String)

        var symbol: String {
            switch self {
            case .waiting, .sending: return "⏳"
            case .done: return "✅"
            case .failed: return "❌"
            }
        }
    }

    /// Why the Vault copy is skipped, or nil to keep one (call 9: over the
    /// cap, send to public servers only).
    static func vaultSkip(size: Int64) -> String? {
        size > vaultCap ? "Over 256 MB: your Vault can't keep it. It goes to your public servers only." : nil
    }

    /// The event may go out once one public server has the file.
    static func canPublish(_ rows: [String: Status]) -> Bool {
        rows.values.contains { if case .done = $0 { return true } else { return false } }
    }

    /// The finished URLs in server order: the event's `audio`/`fallback` list.
    static func hostedURLs(order: [String], rows: [String: Status]) -> [String] {
        order.compactMap { if case .done(let url)? = rows[$0] { return url } else { return nil } }
    }

    /// The MIME type for a file name, for the event and the upload.
    static func mime(forExtension ext: String) -> String? {
        switch ext.lowercased() {
        case "mp3": return "audio/mpeg"
        case "m4a", "mp4", "aac": return "audio/mp4"
        case "ogg", "oga": return "audio/ogg"
        case "opus": return "audio/opus"
        case "wav": return "audio/wav"
        case "flac": return "audio/flac"
        default: return nil
        }
    }
}
