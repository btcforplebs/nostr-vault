import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// One photo or video waiting to go out in a DM. Only a reference and a small
/// thumbnail are kept until its turn to send (DMMultiAttach: up to 10), so ten
/// picks don't hold ten photos in memory: a picked photo is read again when it
/// sends, a video waits as a file on disk.
struct DMPickedMedia: Identifiable {
    enum Source {
        /// From the photo picker; its bytes are read when it sends.
        case pickedPhoto(PhotosPickerItem, isGIF: Bool)
        /// Pasted or dropped: the provider is gone afterwards, so the bytes stay.
        case photoData(Data)
        case video(DMVideoAttachment)
        /// Picked from your vault: already hosted, it goes as its link (ChatHostedMedia).
        case hosted(ChatHostedMedia)
    }

    let id = UUID()
    let source: Source
    let preview: Image?
    /// Why the last try didn't send; shown in red, and Retry sends it again.
    var failure: String?

    var isVideo: Bool {
        switch source {
        case .video: return true
        case .hosted(let media): return media.isVideo
        default: return false
        }
    }

    /// A vault item: shown from its link rather than a thumbnail.
    var hosted: ChatHostedMedia? { if case .hosted(let media) = source { return media } else { return nil } }

    /// A video's copy on disk goes with it.
    func discard() {
        if case .video(let video) = source { video.discard() }
    }

    enum PrepareError: LocalizedError {
        case unreadable, tooBig
        var errorDescription: String? {
            switch self {
            case .unreadable: return "Couldn't read that photo."
            case .tooBig: return "That photo is too big to send (at most 50 MB)."
            }
        }
    }

    /// The photo as it goes out. GIFs keep their frames with the extra blocks
    /// stripped (GIFStrip); other photos are re-encoded, which also drops the
    /// location the camera wrote into them. At most 50 MB, as the web.
    @MainActor
    func preparedPhoto() async throws -> (data: Data, mimeType: String) {
        let raw: Data
        switch source {
        case .pickedPhoto(let item, _):
            guard let data = try? await item.loadTransferable(type: Data.self) else { throw PrepareError.unreadable }
            raw = data
        case .photoData(let data):
            raw = data
        case .video, .hosted:
            throw PrepareError.unreadable
        }
        guard raw.count <= 50 * 1024 * 1024 else { throw PrepareError.tooBig }
        if GIFStrip.isGIF(raw) {
            guard let stripped = try? GIFStrip.strip(raw) else { throw PrepareError.unreadable }
            return (stripped, "image/gif")
        }
        guard let photo = DMPhotoQuality.prepared(raw, quality: UploadQuality.current) else { throw PrepareError.unreadable }
        return (photo.data, photo.mimeType)
    }

    /// A small preview from the photo's bytes, without decoding it at full size.
    static func thumbnail(from data: Data) -> Image? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 256,
              ] as CFDictionary) else { return nil }
        #if canImport(UIKit)
        return Image(uiImage: UIImage(cgImage: cg))
        #else
        return Image(nsImage: NSImage(cgImage: cg, size: .zero))
        #endif
    }
}

/// The photos and videos picked for the next DM, in the order they were added.
@MainActor
@Observable
final class DMAttachmentTray {
    private(set) var items: [DMPickedMedia] = []

    /// Picks still being copied in (a video from iCloud can take a while).
    /// Send waits for them: the message used to go without the photo.
    private var reads = 0
    var isReading: Bool { reads > 0 }

    func reading(_ work: () async -> Void) async {
        reads += 1
        defer { reads -= 1 }
        await work()
    }

    var isEmpty: Bool { items.isEmpty }
    var failedCount: Int { items.filter { $0.failure != nil }.count }
    func room(nip04: Bool) -> Int { DMMultiAttach.room(current: items.count, nip04: nip04) }

    /// Adds one item; in a NIP-04 chat it replaces the one there.
    /// False when the message already holds ten.
    @discardableResult
    func add(_ item: DMPickedMedia, nip04: Bool) -> Bool {
        if nip04 { discardAll() }
        guard DMMultiAttach.room(current: items.count, nip04: nip04) > 0 else {
            item.discard()
            return false
        }
        items.append(item)
        return true
    }

    func remove(_ id: DMPickedMedia.ID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items.remove(at: index).discard()
    }

    /// Taken off the tray once it has gone out; its file is the sender's to delete.
    func sent(_ id: DMPickedMedia.ID) {
        items.removeAll { $0.id == id }
    }

    func markFailed(_ id: DMPickedMedia.ID, reason: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].failure = reason
    }

    func clearFailures() {
        for index in items.indices { items[index].failure = nil }
    }

    /// Hands the items over, files and all, marked with why they didn't go
    /// (`reason` nil: they weren't being sent).
    func takeAll(reason: String?) -> [DMPickedMedia] {
        defer { items.removeAll() }
        guard let reason else { return items }
        return items.map { var item = $0; item.failure = reason; return item }
    }

    /// Puts back items held while the chat was closed; returns the ones that don't fit.
    func putBack(_ held: [DMPickedMedia]) -> [DMPickedMedia] {
        let fits = held.prefix(max(0, DMMultiAttach.room(current: items.count, nip04: false)))
        items += fits
        return Array(held.dropFirst(fits.count))
    }

    func discardAll() {
        items.forEach { $0.discard() }
        items.removeAll()
    }

    // MARK: Adding from the picker, a drop, or the clipboard

    /// A failure, with the reason, when the item couldn't be read.
    static func media(from item: PhotosPickerItem) async -> Result<DMPickedMedia, PickError> {
        if DMVideoAttachment.isVideo(item) {
            guard let video = await DMVideoAttachment.load(item) else { return .failure(.video) }
            return .success(DMPickedMedia(source: .video(video), preview: await video.poster()))
        }
        // Read once for the thumbnail, then let go: it is read again when it sends.
        guard let data = try? await item.loadTransferable(type: Data.self) else { return .failure(.photo) }
        let isGIF = item.supportedContentTypes.contains { $0.conforms(to: .gif) }
        return .success(DMPickedMedia(source: .pickedPhoto(item, isGIF: isGIF), preview: DMPickedMedia.thumbnail(from: data)))
    }

    static func media(from provider: NSItemProvider) async -> Result<DMPickedMedia, PickError> {
        switch await DroppedMedia.load(provider, acceptingVideo: true) {
        case .image(let data, _)?:
            return photo(data)
        case .video(let file, let type)?:
            let video = DMVideoAttachment(file: file, type: type)
            return .success(DMPickedMedia(source: .video(video), preview: await video.poster()))
        case nil:
            return .failure(.either)
        }
    }

    /// What's on the clipboard: a video, else a photo. nil when neither.
    static func pasted() async -> Result<DMPickedMedia, PickError>? {
        guard PlatformClipboard.hasVideo() else { return PlatformClipboard.getImageData().map(photo) }
        guard var file = await PlatformClipboard.copyVideoToTemporaryFile() else { return .failure(.video) }
        // The tray deletes its file when done, so it is never the one you copied.
        let temporary = FileManager.default.temporaryDirectory
        if !file.standardizedFileURL.path.hasPrefix(temporary.standardizedFileURL.path) {
            let copy = temporary.appendingPathComponent("pasted-video-\(UUID().uuidString.prefix(8))")
                .appendingPathExtension(file.pathExtension)
            guard (try? FileManager.default.copyItem(at: file, to: copy)) != nil else { return .failure(.video) }
            file = copy
        }
        let video = DMVideoAttachment(file: file, type: UTType(filenameExtension: file.pathExtension) ?? .mpeg4Movie)
        return .success(DMPickedMedia(source: .video(video), preview: await video.poster()))
    }

    static let nothingToPaste = "There's no photo or video on the clipboard."

    /// Pasted or dropped bytes. Over 50 MB is refused here, while you are
    /// still looking, rather than when it sends.
    static func photo(_ data: Data) -> Result<DMPickedMedia, PickError> {
        guard data.count <= 50 * 1024 * 1024 else { return .failure(.tooBig) }
        guard let preview = DMPickedMedia.thumbnail(from: data) else { return .failure(.photo) }
        return .success(DMPickedMedia(source: .photoData(data), preview: preview))
    }

    enum PickError: Error {
        case photo, video, either, tooBig
        var message: String {
            switch self {
            case .photo: return "Couldn't read that photo."
            case .video: return "Couldn't read that video."
            case .either: return "Couldn't read that photo or video."
            case .tooBig: return DMPickedMedia.PrepareError.tooBig.errorDescription ?? ""
            }
        }
    }
}
