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

    /// url → width / height, from every `imeta` tag with a usable `dim`
    /// (`1920x1080`), so a chat photo or video is drawn at its own shape
    /// before it has loaded.
    static func aspects(_ tags: [[String]]) -> [String: Double] {
        var out: [String: Double] = [:]
        for tag in tags where tag.first == "imeta" {
            var url: String?
            var ratio: Double?
            for field in tag.dropFirst() {
                if field.hasPrefix("url ") { url = String(field.dropFirst(4)).trimmingCharacters(in: .whitespaces) }
                if field.hasPrefix("dim ") {
                    ratio = MediaMosaicLayout.aspect(fromDim: String(field.dropFirst(4)).trimmingCharacters(in: .whitespaces))
                }
            }
            if let url, let ratio, !url.isEmpty { out[url] = ratio }
        }
        return out
    }

    /// The aspect `aspects` gave for a link as it is shown: a bare blob link
    /// is shown with the type's extension added (`displayURL`), so the tag's
    /// url is the shown one without it.
    static func aspect(of url: URL, in aspects: [String: Double]) -> Double? {
        if let ratio = aspects[url.absoluteString] { return ratio }
        let bare = url.deletingPathExtension()
        return isBareBlobLink(bare) ? aspects[bare.absoluteString] : nil
    }

    /// The size a lone photo or video is drawn at in a chat bubble: `width`
    /// wide at its own shape, no crop. A tall one is held to `maxHeight` and
    /// narrowed to keep its shape; a very wide one keeps `minHeight` and is
    /// letterboxed. Unknown shape (not loaded, no `dim`): a square.
    static func bubbleSize(aspect: Double?, width: Double, maxHeight: Double, minHeight: Double = 80) -> (width: Double, height: Double) {
        guard let aspect, aspect > 0, aspect.isFinite, width > 0 else { return (width, min(width, maxHeight)) }
        var w = width
        var h = width / aspect
        if h > maxHeight {
            h = maxHeight
            w = h * aspect
        }
        return (w, max(h, minHeight))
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
