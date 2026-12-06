import Foundation

/// What a chat message's links are, when their path doesn't say: a NIP-92
/// `imeta` tag's `m` for its `url`, or (groups) the type a Blossom server
/// answered for a bare `https://host/<sha256>` link (`ChatMediaTypeProbe`).
/// `DMAttachment.split(_:withVideos:types:)` reads the result.
enum ChatMediaTypes {
    /// url → MIME type, from every `imeta` tag that has both.
    static func imeta(_ tags: [[String]]) -> [String: String] {
        var out: [String: String] = [:]
        for tag in tags where tag.first == "imeta" {
            var url: String?
            var mime: String?
            for field in tag.dropFirst() {
                if field.hasPrefix("url ") { url = String(field.dropFirst(4)).trimmingCharacters(in: .whitespaces) }
                if field.hasPrefix("m ") { mime = String(field.dropFirst(2)).trimmingCharacters(in: .whitespaces).lowercased() }
            }
            if let url, let mime, !url.isEmpty, !mime.isEmpty { out[url] = mime }
        }
        return out
    }

    /// A Blossom blob link with no extension: http(s), last path part a
    /// 64-character hex sha256. Its type can only be learnt from the server.
    static func isBareBlobLink(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              url.host?.isEmpty == false, url.pathExtension.isEmpty else { return false }
        let last = url.lastPathComponent
        return last.count == 64 && last.allSatisfy(\.isHexDigit)
    }

    /// The bare blob links in `text` whose type nobody has told us yet.
    static func unknownBlobLinks(in text: String, known: [String: String]) -> [URL] {
        var out: [URL] = []
        for word in text.split(whereSeparator: { $0 == " " || $0 == "\n" }) {
            let token = DMAttachment.trimmedLink(String(word))
            guard known[token] == nil, let url = URL(string: token), isBareBlobLink(url), !out.contains(url) else { continue }
            out.append(url)
        }
        return out
    }

    /// How the link is shown and opened once its type is known: a bare blob
    /// link gets the type's extension (BUD-01 serves `/<sha256>.<ext>`), so
    /// the photo and video players, which go by extension, take it.
    static func displayURL(_ url: URL, mime: String) -> URL {
        guard isBareBlobLink(url) else { return url }
        return DMAttachment.videoLink(url, extension: DMFile.fileExtension(mime))
    }
}
