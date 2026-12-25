import Foundation

/// A photo or video picked from your vault (the Blossom grid) for a chat
/// message. It is already hosted, so it goes as its link, with no upload; a
/// blob whose link only opens at home is put on your media servers first
/// (`BlossomService.hostLocalBlob`).
/// Not in a NIP-17 DM: there a blob only on this device is read back
/// (`localBytes`) and goes locked like a picked photo, never made public.
struct ChatHostedMedia: Equatable {
    let item: MediaItem

    var mime: String {
        if let m = item.mimeType?.lowercased(), !m.isEmpty { return m }
        switch item.type {
        case .video: return "video/mp4"
        case .image: return item.isAnimatedGIF ? "image/gif" : "image/jpeg"
        default: return "application/octet-stream"
        }
    }

    var isVideo: Bool { mime.hasPrefix("video/") || item.type == .video }

    /// The blob's sha256: its URL's last path part without the extension.
    var sha256: String? {
        let name = item.url.deletingPathExtension().lastPathComponent.lowercased()
        return name.count == 64 && name.allSatisfy(\.isHexDigit) ? name : nil
    }

    /// The imeta for it (NIP-92), when its hash is known.
    func imeta(url: URL) -> [String] {
        var fields = ["imeta", "url \(url.absoluteString)", "m \(mime)"]
        if let sha256 { fields.append("x \(sha256)") }
        if let size = item.size, size > 0 { fields.append("size \(size)") }
        return fields
    }

    enum HostError: LocalizedError {
        case notOnServers, homeServersOnly
        var errorDescription: String? {
            if self == .homeServersOnly { return MediaUploadOutcomeMessage.homeServersOnly }
            return "That one is only on this device and couldn't be put on your media servers. Check them in Settings, then try again."
        }
    }

    /// On this device's relay with a link nobody else can open, so not public yet.
    var isOnThisDeviceOnly: Bool { !PublicMediaLink.opensForEveryone(item.url) }

    /// The blob's bytes from this device's own relay, for a locked DM file.
    @MainActor
    func localBytes(configService: ConfigService, nostrService: NostrService) async throws -> Data {
        guard let sha256 else { throw HostError.notOnServers }
        let blossom = BlossomService(configService: configService, nostrService: nostrService)
        guard let url = URL(string: "\(await blossom.localBlossomURL())/\(sha256)") else { throw HostError.notOnServers }
        let (data, response) = try await blossom.localhostSession.data(from: url)
        let code = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard code == 200 else { throw DMFileTransfer.TransferError.http(code) }
        return data
    }

    /// The link others can open, with its extension (players go by it).
    @MainActor
    func publicURL(configService: ConfigService, nostrService: NostrService) async throws -> URL {
        var url = item.url
        if isOnThisDeviceOnly {
            guard !PublicMediaLink.publicServers(configService.config.activeBlossomMirrors).isEmpty else { throw HostError.homeServersOnly }
            guard let sha256,
                  let hosted = await BlossomService(configService: configService, nostrService: nostrService)
                    .hostLocalBlob(sha256: sha256, contentType: mime)
            else { throw HostError.notOnServers }
            url = hosted
        } else {
            if let sha256 { await BlobsInUse.shared.claim(sha256, by: UUID()) }
            url = item.shareURL(with: configService)
        }
        return DMAttachment.videoLink(url, extension: DMFile.fileExtension(mime))
    }
}
