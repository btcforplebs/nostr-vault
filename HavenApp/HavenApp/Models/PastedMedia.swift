import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What Magic Paste may attach from a link or from the clipboard's own bytes.
enum PastedMedia {
    enum Refusal: LocalizedError, Equatable {
        case status(Int)
        case notMedia
        case tooBig

        var errorDescription: String? {
            switch self {
            case .status(let code): return "That link didn't work (error \(code)). It may have expired."
            case .notMedia: return "Clipboard does not contain an image or media URL"
            case .tooBig: return "That photo is too big to attach (at most 50 MB)."
            }
        }
    }

    static let maxPhotoBytes = 50 * 1024 * 1024

    /// The file extension for what a link answered with, or why it is not
    /// attached. An expired image link often answers with a web page: its
    /// status, its type or its first bytes say so, whatever the link ends in.
    /// - `head`: the first bytes of the answer.
    static func fileExtension(status: Int, contentType: String?, linkExtension: String,
                              head: Data, byteCount: Int) -> Result<String, Refusal> {
        guard (200..<300).contains(status) else { return .failure(.status(status)) }
        guard byteCount > 0 else { return .failure(.notMedia) }
        let mime = (contentType ?? "").split(separator: ";").first
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
        guard mime != "text/html", mime != "application/json", !isWebPage(head) else { return .failure(.notMedia) }
        let ext: String
        let fromLink = linkExtension.lowercased()
        if let fromMime = SupportedMediaFormats.extension(forMime: mime) {
            ext = fromMime
        } else if SupportedMediaFormats.allExtensions.contains(fromLink) {
            ext = fromLink
        } else {
            return .failure(.notMedia)
        }
        let isPhoto = SupportedMediaFormats.imageOrGifExtensions.contains(ext)
        guard !isPhoto || byteCount <= maxPhotoBytes else { return .failure(.tooBig) }
        return .success(ext)
    }

    private static func isWebPage(_ head: Data) -> Bool {
        let start = String(decoding: head.prefix(512), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
            .lowercased()
        return start.hasPrefix("<!doctype html") || start.hasPrefix("<html")
    }

    /// A Mac clipboard often holds a copied picture only as TIFF, which
    /// browsers and most apps can't show. It becomes a PNG when it has clear
    /// parts and a JPEG otherwise; any other picture stays as it is.
    static func readable(_ data: Data) -> Data {
        let magic = data.prefix(4)
        guard magic == Data([0x49, 0x49, 0x2A, 0x00]) || magic == Data([0x4D, 0x4D, 0x00, 0x2A]),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int else { return data }
        let hasAlpha = info[kCGImagePropertyHasAlpha] as? Bool ?? false
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height, 1),
        ]
        let out = NSMutableData()
        let type: UTType = hasAlpha ? .png : .jpeg
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let dest = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil) else { return data }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : data
    }
}
