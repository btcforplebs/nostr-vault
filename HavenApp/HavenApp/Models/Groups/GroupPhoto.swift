import Foundation

/// A photo in a group chat (kind 9): uploaded in the clear to the
/// account's Blossom servers (a NIP-29 group is not end-to-end encrypted,
/// so it goes like a NIP-04 DM's photo, `DMMediaSender.legacyLink`), its
/// link on its own line after the words, and a NIP-92 `imeta` tag so other
/// clients know what it is and its size before loading it.
/// Android twin: none yet.
enum GroupPhoto {
    /// The message text: the words, then the link on its own line.
    static func content(text: String, url: URL) -> String {
        DMAttachment.content(text: text, imageURL: url)
    }

    /// Several: the words, then each link on its own line (GroupMediaSender).
    static func content(text: String, links: [URL]) -> String {
        links.reduce(text.trimmingCharacters(in: .whitespacesAndNewlines)) { DMAttachment.content(text: $0, mediaURL: $1) }
    }

    /// The link as sent: the Blossom URL with the photo's extension when it has none.
    static func link(_ url: URL, mime: String) -> URL {
        DMAttachment.videoLink(url, extension: DMFile.fileExtension(mime))
    }

    /// `["imeta", "url …", "m …", "x …", "size …", "dim WxH"]`; unknown fields left out.
    static func imeta(url: URL, mime: String, sha256: String, byteCount: Int, width: Int?, height: Int?) -> [String] {
        var fields = ["url \(url.absoluteString)", "m \(mime)", "x \(sha256)"]
        if byteCount > 0 { fields.append("size \(byteCount)") }
        if let width, let height, width > 0, height > 0 { fields.append("dim \(width)x\(height)") }
        return ["imeta"] + fields
    }
}
