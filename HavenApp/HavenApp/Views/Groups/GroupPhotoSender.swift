import Foundation
import ImageIO

/// Sends a photo in a group chat (GroupPhoto): prepared like a DM photo
/// (`DMPickedMedia.preparedPhoto`: location dropped, GIF frames kept),
/// uploaded in the clear through the post upload (`ModePostPublisher`, the
/// same one a NIP-04 DM photo uses), then sent as a kind 9 with the link
/// after the words and an `imeta` tag.
@MainActor
struct GroupPhotoSender {
    let ref: GroupRef

    /// nil when it went out; otherwise why not (the words are kept by the caller).
    func send(_ item: DMPickedMedia, text: String) async -> String? {
        do {
            let photo = try await item.preparedPhoto()
            let blob = try await ModePostPublisher.upload(data: photo.data, mimeType: photo.mimeType,
                                                          configService: ConfigService.shared,
                                                          nostrService: NostrService.shared)
            let size = Self.pixelSize(photo.data)
            // A Blossom server may answer `https://host/<sha256>`; other apps tell a photo by its
            // extension, so the link goes out with one (as Android's GroupPhotoUpload does).
            let url = GroupPhoto.link(blob.url, mime: photo.mimeType)
            let imeta = GroupPhoto.imeta(url: url, mime: photo.mimeType, sha256: blob.sha256,
                                         byteCount: blob.byteCount, width: size?.width, height: size?.height)
            return await GroupService.shared.send(GroupPhoto.content(text: text, url: url), to: ref,
                                                  extraTags: [imeta])
        } catch {
            return error.localizedDescription
        }
    }

    private static func pixelSize(_ data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return (w, h)
    }
}
