import Foundation
import CoreGraphics

// MARK: - NIP-92 media hints

/// What a note's `imeta` tag says about a media URL before any byte of it
/// downloads: pixel size, MIME type, blurhash, byte size, the host's small
/// copies (`thumb`, `image`) and the sha256 (`x`). The media engine reads
/// `bytes` for its size rules and `smallCopy` for the small copy
/// (MediaPolicy; Logen 677c419b: only imeta thumb/image, then the original).
struct MediaHint: Equatable {
    var size: CGSize?
    var mime: String?
    var blurhash: String?
    /// imeta `size`: the file's byte count.
    var bytes: Int64?
    /// imeta `thumb`: a small copy of the picture (NIP-92/94).
    var thumb: URL?
    /// imeta `image`: a preview picture (a video's poster, or a photo's preview).
    var image: URL?
    /// imeta `x`: the file's sha256, lowercased.
    var sha256: String?
    /// Two notes named different small copies, hashes or sizes for this
    /// link: none of them is trusted (MediaHints.merge).
    var disputed = false

    /// The host's small copy of a photo: `thumb`, else `image`. Never a
    /// resize service (Logen 677c419b).
    var smallCopy: URL? { thumb ?? image }

    /// width / height, when the note published a usable `dim`.
    var aspectRatio: CGFloat? {
        guard let size, size.width > 0, size.height > 0 else { return nil }
        return size.width / size.height
    }
}

/// URL-keyed store of `imeta` hints, filled as feed notes are built. Media
/// views read it to reserve a photo's real height up front (so the row does not
/// resize when the image lands) and to classify extensionless uploads without a
/// HEAD request. Keyed by URL rather than stored on `FeedNote` so every view
/// that renders a URL benefits without threading the note through.
final class MediaHints: @unchecked Sendable {
    static let shared = MediaHints()

    private final class Box {
        let hint: MediaHint
        init(_ hint: MediaHint) { self.hint = hint }
    }

    private let cache: NSCache<NSURL, Box> = {
        let cache = NSCache<NSURL, Box>()
        cache.countLimit = 4000
        return cache
    }()

    func hint(for url: URL) -> MediaHint? {
        cache.object(forKey: url as NSURL)?.hint
    }

    func register(tags: [[String]]) {
        for tag in tags where tag.first == "imeta" {
            guard let (url, hint) = Self.parse(imeta: tag) else { continue }
            let merged = Self.merge(cache.object(forKey: url as NSURL)?.hint, hint)
            cache.setObject(Box(merged), forKey: url as NSURL)
        }
    }

    /// Any note can name any link in its imeta, so the fields that pick
    /// which bytes are shown (`thumb`, `image`, `x`) or whether a tap is
    /// needed (`size`) only count while every note agrees on them. When two
    /// notes disagree, they are dropped for that link and stay dropped: the
    /// original loads by its link, as if no note had said anything (Tron
    /// #3598 review). Layout-only fields keep the first note's value.
    static func merge(_ old: MediaHint?, _ new: MediaHint) -> MediaHint {
        guard var hint = old else { return new }
        if hint.disputed { return hint }
        let agrees = hint.thumb == new.thumb && hint.image == new.image
            && hint.sha256 == new.sha256 && hint.bytes == new.bytes
        if !agrees {
            hint.thumb = nil
            hint.image = nil
            hint.sha256 = nil
            hint.bytes = nil
            hint.disputed = true
        }
        hint.size = hint.size ?? new.size
        hint.mime = hint.mime ?? new.mime
        hint.blurhash = hint.blurhash ?? new.blurhash
        return hint
    }

    /// Parses one flat NIP-92 tag: `["imeta", "url …", "dim 1920x1080", "m image/jpeg", …]`.
    /// Returns nil when the tag has no URL or carries nothing useful.
    static func parse(imeta tag: [String]) -> (URL, MediaHint)? {
        var url: URL?
        var hint = MediaHint()
        for field in tag.dropFirst() {
            guard let space = field.firstIndex(of: " ") else { continue }
            let key = field[..<space]
            let value = field[field.index(after: space)...].trimmingCharacters(in: .whitespaces)
            switch key {
            case "url":
                url = URL(string: value)
            case "dim":
                let parts = value.lowercased().split(separator: "x")
                if parts.count == 2, let w = Double(parts[0]), let h = Double(parts[1]), w > 0, h > 0 {
                    hint.size = CGSize(width: w, height: h)
                }
            case "m":
                if !value.isEmpty { hint.mime = value }
            case "blurhash":
                if !value.isEmpty { hint.blurhash = value }
            case "size":
                if let n = Int64(value), n > 0 { hint.bytes = n }
            case "thumb":
                hint.thumb = webURL(value)
            case "image":
                hint.image = webURL(value)
            case "x":
                if value.count == 64, value.allSatisfy(\.isHexDigit) { hint.sha256 = value.lowercased() }
            default:
                continue
            }
        }
        guard let url, hint != MediaHint() else { return nil }
        return (url, hint)
    }

    /// Only http(s) small copies count; a `thumb` on another scheme is ignored.
    private static func webURL(_ value: String) -> URL? {
        guard value.hasPrefix("https://") || value.hasPrefix("http://") else { return nil }
        return URL(string: value)
    }
}
