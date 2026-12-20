import CryptoKit
import Foundation

/// The pure parts of Podcast Index's API (api.podcastindex.org), used only
/// to find a show's feed from a boost note's `podcast:guid` when the note
/// links no page that names it (Logen 2026-12-19). The network part is
/// `PodcastIndexClient`.
///
/// Docs: https://podcastindex-org.github.io/docs-api/
enum PodcastIndexAPI {
    static let base = "https://api.podcastindex.org/api/1.0"

    struct Credentials: Equatable, Sendable {
        let key: String
        let secret: String

        /// Both set, or nil.
        init?(key: String?, secret: String?) {
            let k = (key ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let s = (secret ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            // An unfilled build setting arrives as "$(…)" or a placeholder.
            guard !k.isEmpty, !s.isEmpty, !k.hasPrefix("$("), !s.hasPrefix("$("),
                  !k.contains("REPLACE_ME"), !s.contains("REPLACE_ME") else { return nil }
            self.key = k
            self.secret = s
        }
    }

    /// `podcasts/byguid?guid=…`. Nil for a GUID that isn't one: it goes in
    /// a URL, so only letters, digits and dashes are sent.
    static func byGUIDURL(_ guid: String) -> URL? {
        let g = guid.trimmingCharacters(in: .whitespaces)
        guard !g.isEmpty, g.count <= 128,
              g.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || $0 == "-" }),
              g.allSatisfy(\.isASCII) else { return nil }
        return URL(string: "\(base)/podcasts/byguid?guid=\(g)")
    }

    /// The four headers every call carries: the key, the time, and
    /// `Authorization` = hex SHA-1 of key + secret + time.
    static func headers(_ c: Credentials, now: Date, userAgent: String) -> [String: String] {
        let date = String(Int(now.timeIntervalSince1970))
        let digest = Insecure.SHA1.hash(data: Data((c.key + c.secret + date).utf8))
        return [
            "User-Agent": userAgent,
            "X-Auth-Key": c.key,
            "X-Auth-Date": date,
            "Authorization": digest.map { String(format: "%02x", $0) }.joined(),
        ]
    }

    /// What `byguid` says about a show.
    struct Show: Equatable, Sendable {
        let feedURL: URL
        let title: String?
        let artworkURL: URL?
    }

    /// The show in a `byguid` reply, only when the index files it under
    /// the GUID asked for and its feed is https.
    static func show(in data: Data, guid: String) -> Show? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let feed = root["feed"] as? [String: Any],
              let url = (feed["url"] as? String).flatMap(httpsURL),
              let filed = feed["podcastGuid"] as? String,
              filed.lowercased() == guid.trimmingCharacters(in: .whitespaces).lowercased()
        else { return nil }
        let art = [feed["artwork"], feed["image"]].compactMap { ($0 as? String).flatMap(httpsURL) }.first
        let title = (feed["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return Show(feedURL: url, title: title?.isEmpty == false ? title : nil, artworkURL: art)
    }

    private static func httpsURL(_ s: String) -> URL? {
        guard let u = URL(string: s.trimmingCharacters(in: .whitespacesAndNewlines)),
              u.scheme?.lowercased() == "https", u.host?.isEmpty == false else { return nil }
        return u
    }
}
