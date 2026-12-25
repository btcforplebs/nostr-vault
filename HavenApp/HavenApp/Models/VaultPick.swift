import Foundation
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// A file picked from this device's vault for a note. Its link is only good
/// if someone else can open it; otherwise the file goes up like any photo.
enum VaultPick {
    /// The server a note's link names: the link without its last part.
    static func server(of link: URL) -> String {
        let base = link.deletingLastPathComponent().absoluteString
        return base.hasSuffix("/") ? String(base.dropLast()) : base
    }

    /// `asking` is only called for a link that could work. A server that
    /// doesn't answer may well have the file, so its link is kept.
    static func mustGoUp(link: URL, asking: () async -> BlobPresence) async -> Bool {
        if !PublicMediaLink.opensForEveryone(link) { return true }
        return await asking() == .absent
    }

    /// What the file is, going by what is in it. The vault lists a file it
    /// doesn't know under Other, and an older QuickTime video is one of those:
    /// taken for a photo, its location would not be found. `listed` stands
    /// when neither a photo nor a movie can be read out of it.
    static func contentType(of blob: URL, listed: UTType) async -> UTType {
        if let source = CGImageSourceCreateWithURL(blob as CFURL, nil),
           let found = (CGImageSourceGetType(source) as String?).flatMap({ UTType($0) }) { return found }
        if listed.conforms(to: .audiovisualContent) { return listed }
        // AVFoundation goes by the name too.
        guard let named = namedCopy(of: blob, type: .quickTimeMovie) else { return listed }
        defer { try? FileManager.default.removeItem(at: named) }
        guard let tracks = try? await AVURLAsset(url: named).load(.tracks), !tracks.isEmpty else { return listed }
        return .quickTimeMovie
    }

    /// The vault names a file by its hash alone; location removal and video
    /// reading go by the extension, so the upload works on a named copy.
    static func namedCopy(of blob: URL, type: UTType) -> URL? {
        let ext = type.preferredFilenameExtension
            ?? (type.conforms(to: .audiovisualContent) ? "mov" : type.conforms(to: .image) ? "jpg" : "bin")
        let copy = FileManager.default.temporaryDirectory
            .appendingPathComponent("vault-pick-\(UUID().uuidString)").appendingPathExtension(ext)
        do {
            try FileManager.default.copyItem(at: blob, to: copy)
            return copy
        } catch {
            return nil
        }
    }
}

/// Whether one Blossom server holds a blob.
enum BlobPresence: Sendable, Equatable {
    case present
    case absent
    /// The server did not answer (offline, timeout, 5xx), so we do not know.
    case unreachable
}
