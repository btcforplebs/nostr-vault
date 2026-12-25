import Foundation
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
        if MediaShareLink.isLoopback(link) { return true }
        return await asking() == .absent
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
