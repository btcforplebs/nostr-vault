import Foundation

/// A YouTube video link, read from its URL alone.
///
/// A YouTube watch page is a large HTML download, and in the EU it often
/// redirects to a consent page with no preview tags at all. The thumbnail can
/// be built from the video ID with no lookup, and the title comes from
/// YouTube's small oEmbed JSON. Android: YouTubeLink.kt; web: youtube-link.js.
enum YouTubeLink {
    private static let watchHosts: Set<String> = [
        "youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com",
        "youtube-nocookie.com", "www.youtube-nocookie.com",
    ]
    /// Paths whose next segment is the video ID.
    private static let idPaths: Set<String> = ["shorts", "live", "embed", "v"]

    /// The 11-character video ID, or nil when `url` is not a YouTube video.
    static func videoId(from url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host?.lowercased() else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        if host == "youtu.be" || host == "www.youtu.be" {
            return parts.first.flatMap(valid)
        }
        guard watchHosts.contains(host) else { return nil }
        if parts.first == "watch" || (parts.isEmpty && host == "music.youtube.com") {
            let v = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "v" }?.value
            return v.flatMap(valid)
        }
        if parts.count >= 2, idPaths.contains(parts[0]) {
            return valid(parts[1])
        }
        return nil
    }

    /// True for a `/shorts/<id>` link.
    static func isShort(_ url: URL) -> Bool {
        url.path.split(separator: "/").first == "shorts" && videoId(from: url) != nil
    }

    /// 320×180, a true 16:9 frame with no letterbox bars. `hqdefault` is 4:3
    /// letterboxed and `maxresdefault` is missing on many videos.
    static func thumbnailURL(videoId: String) -> URL {
        URL(string: "https://i.ytimg.com/vi/\(videoId)/mqdefault.jpg")!
    }

    /// The canonical watch page, used for oEmbed whatever form the link had.
    static func watchURL(videoId: String) -> URL {
        URL(string: "https://www.youtube.com/watch?v=\(videoId)")!
    }

    static func oEmbedURL(videoId: String) -> URL {
        var components = URLComponents(string: "https://www.youtube.com/oembed")!
        components.queryItems = [
            URLQueryItem(name: "url", value: watchURL(videoId: videoId).absoluteString),
            URLQueryItem(name: "format", value: "json"),
        ]
        return components.url!
    }

    /// Title and channel from an oEmbed reply; nil when it has no title.
    static func parseOEmbed(_ data: Data) -> (title: String, author: String?)? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let title = (object["title"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else { return nil }
        let author = (object["author_name"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (title, author?.isEmpty == false ? author : nil)
    }

    private static func valid(_ id: String) -> String? {
        guard id.count == 11,
              id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        else { return nil }
        return id
    }
}
