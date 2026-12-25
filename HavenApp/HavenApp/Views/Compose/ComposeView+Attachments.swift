import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import CryptoKit
import AVFoundation
import ImageIO
#if canImport(UIKit)
import UIKit
#endif

extension ComposeView {
    /// What loading one picked item came to.
    enum PickedLoad {
        case attachment(Attachment)
        case failed(String)
    }

    /// Attaches what was picked, in the order it was picked. The loads run
    /// side by side; each attaches only once every photo picked before it
    /// has (ComposerPlacement.deliverInPickedOrder), so the attachment list,
    /// the links in the text and the `imeta` tags all keep the author's order.
    func loadSelectedItems() {
        let items = selectedItems
        guard !items.isEmpty else { return }
        selectedItems = []
        note.picks.begin()
        let loads: [() async -> PickedLoad] = items.map { item in
            // Check ALL supported content types — .first can be a non-video type
            // even for videos (e.g. HEVC, iCloud items, combined pickers).
            let isVideo = item.supportedContentTypes.contains { $0.conforms(to: .movie) || $0.conforms(to: .video) }
            let contentType = item.supportedContentTypes.first ?? .image
            return isVideo
                ? { await self.loadVideoItem(item, contentType: contentType) }
                : { await self.loadImageItem(item, contentType: contentType) }
        }
        Task { @MainActor in
            var failed = false
            await ComposerPlacement.deliverInPickedOrder(loads) { result in
                switch result {
                case .attachment(let attachment): self.appendAttachment(attachment)
                case .failed(let message):
                    failed = true
                    self.error = message
                }
            }
            note.picks.end(failed: failed)
        }
    }

    private func loadVideoItem(_ item: PhotosPickerItem, contentType: UTType) async -> PickedLoad {
        // Try file-based ImportedVideoFile first, fall back to Data if the system
        // can't provide a .movie file representation (HEVC transcoding, iCloud, etc.).
        if let video = try? await item.loadTransferable(type: ImportedVideoFile.self) {
            let derivedType = UTType(filenameExtension: video.url.pathExtension) ?? contentType
            let thumbnail = await generateVideoThumbnail(url: video.url)
            return .attachment(Attachment(data: nil, fileURL: video.url, type: derivedType, thumbnail: thumbnail))
        }
        guard let data = try? await item.loadTransferable(type: Data.self) else {
            return .failed("Failed to load video file.")
        }
        // Fallback: write bytes to temp file so the upload can stream from disk.
        let videoType = item.supportedContentTypes.first { $0.conforms(to: .movie) || $0.conforms(to: .video) } ?? contentType
        let ext = videoType.preferredFilenameExtension ?? "mp4"
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("haven-upload-\(UUID().uuidString)")
            .appendingPathExtension(ext)
        do {
            try data.write(to: dest)
        } catch {
            return .failed("Failed to load video: \(error.localizedDescription)")
        }
        let derivedType = UTType(filenameExtension: ext) ?? videoType
        let thumbnail = await generateVideoThumbnail(url: dest)
        return .attachment(Attachment(data: nil, fileURL: dest, type: derivedType, thumbnail: thumbnail))
    }

    private func loadImageItem(_ item: PhotosPickerItem, contentType: UTType) async -> PickedLoad {
        let quality = UploadQuality.current
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                return .failed("Failed to load media.")
            }
            // Off the main thread: a 48 MP photo takes a moment to shrink.
            let photo = await Task.detached(priority: .userInitiated) {
                ImageCompressor.prepare(data, type: contentType, quality: quality)
            }.value
            return .attachment(Attachment(data: photo.data, fileURL: nil, type: photo.type, thumbnail: nil))
        } catch {
            #if DEBUG
            print("Failed to load media: \(error)")
            #endif
            return .failed("Failed to load media: \(error.localizedDescription)")
        }
    }

    /// Attaches dragged-in media in the order it was dropped, as far as the
    /// note has room; the rest meets the attachment limit's message.
    @MainActor
    func attachDropped(_ providers: [NSItemProvider]) async {
        note.picks.begin()
        var failed = false
        defer { note.picks.end(failed: failed) }
        var loaded: [DroppedMedia] = []
        for provider in providers.prefix(remainingAttachmentSlots + 1) {
            if let media = await DroppedMedia.load(provider, acceptingVideo: true) { loaded.append(media) }
        }
        guard !loaded.isEmpty else {
            failed = true
            error = "Couldn't read what was dropped."
            return
        }
        for media in loaded {
            switch media {
            case .image(let data, let type):
                let quality = UploadQuality.current
                let photo = await Task.detached(priority: .userInitiated) {
                    ImageCompressor.prepare(data, type: type, quality: quality)
                }.value
                addImage(photo)
            case .video(let url, let type):
                let thumbnail = await generateVideoThumbnail(url: url)
                appendAttachment(Attachment(data: nil, fileURL: url, type: type, thumbnail: thumbnail))
            }
        }
    }

    /// An image from the photo picker or a drop, already through
    /// `ImageCompressor` (Standard: 2048 px JPEG, no metadata).
    private func addImage(_ photo: ImageCompressor.Output) {
        self.appendAttachment(Attachment(
            data: photo.data,
            fileURL: nil,
            type: photo.type,
            thumbnail: nil
        ))
    }

    /// Computes the SHA256 of a file by streaming it in 1 MB chunks so large
    /// videos don't sit fully in memory.
    nonisolated static func streamingSHA256(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        let chunkSize = 1 << 20  // 1 MiB
        while true {
            let chunk: Data
            do {
                chunk = try handle.read(upToCount: chunkSize) ?? Data()
            } catch {
                return nil
            }
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().compactMap { String(format: "%02x", $0) }.joined()
    }

    /// The Blossom SHA-256 a blob URL is named by, if its last path component
    /// is one (`<64 hex>` or `<64 hex>.<ext>`).
    nonisolated static func blossomHash(in url: URL) -> String? {
        let name = url.deletingPathExtension().lastPathComponent.lowercased()
        return name.count == 64 && name.allSatisfy(\.isHexDigit) ? name : nil
    }

    /// Pixel dimensions of encoded image bytes, read from the image's own
    /// header rather than by decoding it — an `imeta dim` is worth one header
    /// read, not a full decode of a 12-megapixel photo.
    nonisolated static func pixelSize(ofImageData data: Data) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0
        else { return nil }
        return CGSize(width: width, height: height)
    }

    /// Displayed dimensions of a video track: `naturalSize` is pre-rotation, so
    /// a portrait clip shot on a phone reports landscape unless the track's
    /// preferred transform is applied. Getting this backwards would reserve a
    /// sideways box in every client that trusts our `dim`.
    nonisolated static func pixelSize(ofVideoAt url: URL) async -> CGSize? {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let naturalSize = try? await track.load(.naturalSize),
              let transform = try? await track.load(.preferredTransform)
        else { return nil }
        let oriented = naturalSize.applying(transform)
        let size = CGSize(width: abs(oriented.width), height: abs(oriented.height))
        guard size.width > 0, size.height > 0 else { return nil }
        return size
    }

    /// How many attachments one note carries. The editor's grid, the upload
    /// progress copy and every reader's media layout assume a small number.
    static let maxAttachments = 4

    /// Adds an attachment unless the note is already full.
    ///
    /// The picker paths used to append unconditionally: `maxSelectionCount`
    /// floors at 1, so a note already holding four could still take a fifth,
    /// and nothing ever told the author there was a limit — they met it as
    /// buttons that stopped responding.
    @discardableResult
    private func appendAttachment(_ attachment: Attachment) -> Bool {
        // Read after the composer closed: nothing to attach it to, and it
        // must not go up to the servers.
        guard !note.picks.isClosed else {
            if let fileURL = attachment.fileURL { try? FileManager.default.removeItem(at: fileURL) }
            return false
        }
        guard attachments.count < Self.maxAttachments else {
            if let fileURL = attachment.fileURL {
                try? FileManager.default.removeItem(at: fileURL)
            }
            error = "A note can carry \(Self.maxAttachments) attachments."
            return false
        }
        attachments.append(attachment)
        // Its link goes in where the caret is now, once the upload lands.
        note.anchors[attachment.id] = min(note.selection.location + note.selection.length, content.utf16.count)
        // Behind another upload: sign its authorisation while it waits. The
        // first one signs its own straight away; preparing it too would ask
        // a remote signer twice.
        if note.unfinishedUploads > 1 { prepareUploadAuth(for: attachment) }
        startUpload(for: attachment.id)
        return true
    }

    /// Signs the attachment's Blossom upload authorisation while the author is
    /// still writing.
    ///
    /// Posting a photo used to cost two signer round trips back to back — the
    /// authorisation, then the note — and a four-photo note five, all of them
    /// after the tap. The hash is the only thing the authorisation is scoped
    /// to and it is known the moment the file is attached, so the signer can
    /// answer for it now; `BlossomService` hands the stored answer to the
    /// upload. Nothing depends on it finishing: the upload path signs its own
    /// if this has not landed.
    private func prepareUploadAuth(for attachment: Attachment) {
        let blossom = blossomService
        if let data = attachment.data {
            Task.detached(priority: .utility) {
                let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                blossom.prepareUploadAuth(sha256: hash)
            }
        } else if let fileURL = attachment.fileURL {
            Task.detached(priority: .utility) {
                guard let hash = ComposeView.streamingSHA256(of: fileURL) else { return }
                blossom.prepareUploadAuth(sha256: hash)
            }
        }
        // Media already on the relay carries neither: it is not uploaded, so
        // it needs no authorisation.
    }

    /// Attaches media that already lives on the relay. It shows in the
    /// attachment strip like a fresh upload, but posting skips the upload and
    /// publishes its existing URL.
    func attachRelayMedia(_ item: MediaItem) {
        let type: UTType
        if let mime = item.mimeType, let t = UTType(mimeType: mime) {
            type = t
        } else if item.isAnimatedGIF {
            type = .gif
        } else {
            switch item.type {
            case .video: type = .movie
            case .audio: type = .audio
            default: type = .image
            }
        }
        appendAttachment(Attachment(
            data: nil,
            fileURL: nil,
            type: type,
            url: item.shareURL(with: configService),
            isUploaded: true,
            relayBlobFile: configService.relayDataDir
                .appendingPathComponent(configService.config.blossomPath)
                .appendingPathComponent(item.url.lastPathComponent),
            pickedFromVault: true
        ))
    }

    /// The composer closed: stop uploads still going and drop the temp copies.
    func cleanupAttachmentTempFiles() {
        for task in note.uploads.values { task.cancel() }
        for attachment in attachments {
            if let fileURL = attachment.fileURL {
                try? FileManager.default.removeItem(at: fileURL)
            }
        }
    }

    private func generateVideoThumbnail(url: URL) async -> PlatformImage? {
        await withCheckedContinuation { continuation in
            let asset = AVAsset(url: url)
            let imageGenerator = AVAssetImageGenerator(asset: asset)
            imageGenerator.appliesPreferredTrackTransform = true
            let time = CMTime(seconds: 0.0, preferredTimescale: 600)
            imageGenerator.generateCGImagesAsynchronously(forTimes: [NSValue(time: time)]) { _, cgImage, _, _, error in
                if let cgImage = cgImage {
                    #if os(macOS)
                    continuation.resume(returning: NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height)))
                    #else
                    continuation.resume(returning: UIImage(cgImage: cgImage))
                    #endif
                } else {
                    #if DEBUG
                    if let error = error {
                        print("Error generating video thumbnail: \(error)")
                    }
                    #endif
                    continuation.resume(returning: nil)
                }
            }
        }
    }
    
    /// Downloads a picked GIF and adds it as an attachment. Each source
    /// downloads through its own client so the size cap and the GIF-magic
    /// check stay with the service that knows the host.
    func attachGif(_ item: GifItem) {
        // nostr.build GIFs are already hosted: post the link unless the user
        // asked to keep a copy on their own Blossom servers.
        if item.source == .nostrBuild && !ConfigService.shared.config.saveGifsToBlossom {
            // In at the caret, like a photo's link.
            let caret = min(note.selection.location + note.selection.length, content.utf16.count)
            note.appEdited = true
            content = ComposerPlacement.insert(item.attachURL.absoluteString, at: caret, in: content).text
            return
        }
        guard !isAttachmentLimitReached, !isFetchingGif else { return }
        isFetchingGif = true
        note.picks.begin()
        Task {
            do {
                let data: Data
                var type: UTType = .gif
                switch item.source {
                case .nostrBuild:
                    let file = try await NostrBuildGifService.download(item.attachURL)
                    data = file.data
                    if file.isWebP { type = .webP }
                }
                await MainActor.run {
                    appendAttachment(Attachment(data: data, fileURL: nil, type: type))
                    isFetchingGif = false
                    note.picks.end()
                }
            } catch {
                await MainActor.run {
                    self.error = "Could not fetch GIF: \(error.localizedDescription)"
                    isFetchingGif = false
                    note.picks.end(failed: true)
                }
            }
        }
    }

    /// A finished meme from the Meme editor: a PNG, or an animated GIF for a
    /// GIF meme, uploaded to the media servers like a photo. It skips
    /// `ImageCompressor`, which would turn the sharp lettering into JPEG
    /// (and a GIF into one still frame).
    func attachMeme(_ meme: MemeExport) {
        appendAttachment(Attachment(data: meme.data, fileURL: nil, type: meme.type))
    }

    func handlePasteFromClipboard() {
        guard !isAttachmentLimitReached, !isPastingVideo else { return }

        // A video first, as the Media tab's Magic Paste does: a clip copied in
        // Photos, here or on another device over Universal Clipboard, can
        // come with a still frame beside it, and the image branch would
        // attach that frame instead of the video.
        if PlatformClipboard.hasVideo() {
            isPastingVideo = true
            note.picks.begin()
            Task {
                let video = await PlatformClipboard.copyVideoToTemporaryFile()
                let thumbnail: PlatformImage? = if let video { await generateVideoThumbnail(url: video) } else { nil }
                await MainActor.run {
                    isPastingVideo = false
                    defer { note.picks.end(failed: video == nil) }
                    guard let video else {
                        error = "Couldn't read the video on the clipboard."
                        return
                    }
                    let type = UTType(filenameExtension: video.pathExtension) ?? .movie
                    appendAttachment(Attachment(data: nil, fileURL: video, type: type, thumbnail: thumbnail))
                }
            }
            return
        }

        if PlatformClipboard.hasImage(), let imageData = PlatformClipboard.getImageData() {
            // Detect actual image format from data magic bytes
            let detectedType: UTType
            if imageData.count >= 6 {
                let gif87 = Data("GIF87a".utf8)
                let gif89 = Data("GIF89a".utf8)
                let prefix = imageData.prefix(6)
                if prefix == gif87 || prefix == gif89 {
                    detectedType = .gif
                } else if imageData.prefix(4) == Data([137, 80, 78, 71]) { // PNG magic
                    detectedType = .png
                } else {
                    detectedType = .jpeg
                }
            } else {
                detectedType = .jpeg
            }
            appendAttachment(Attachment(
                data: imageData,
                fileURL: nil,
                type: detectedType
            ))
        } else if let clipboardString = PlatformClipboard.getString() {
            let trimmed = clipboardString.trimmingCharacters(in: .whitespacesAndNewlines)
            if let pasted = URL(string: trimmed),
               (pasted.scheme == "http" || pasted.scheme == "https") {
                attachLink(pasted)
            } else {
                error = "Clipboard does not contain an image or media URL"
            }
        } else {
            error = "Clipboard is empty"
        }
    }

    /// Downloads a pasted media link and attaches the file, once the answer
    /// proves to be a photo or video (`PastedMedia`). To disk, not memory: a
    /// linked video can be hundreds of megabytes.
    private func attachLink(_ link: URL) {
        isPastingVideo = true
        note.picks.begin()
        Task { @MainActor in
            var failed = true
            defer {
                isPastingVideo = false
                note.picks.end(failed: failed)
            }
            guard let (downloaded, response) = try? await URLSession.shared.download(from: link) else {
                error = "Failed to download media from URL"
                return
            }
            defer { try? FileManager.default.removeItem(at: downloaded) }
            let http = response as? HTTPURLResponse
            let bytes = (try? downloaded.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            let head = (try? FileHandle(forReadingFrom: downloaded)).flatMap { handle -> Data? in
                defer { try? handle.close() }
                return try? handle.read(upToCount: 512)
            } ?? Data()
            switch PastedMedia.fileExtension(status: http?.statusCode ?? 200,
                                             contentType: http?.value(forHTTPHeaderField: "Content-Type"),
                                             linkExtension: link.pathExtension, head: head, byteCount: bytes) {
            case .failure(let refusal):
                error = refusal.localizedDescription
            case .success(let ext):
                let type = UTType(filenameExtension: ext)
                if SupportedMediaFormats.videoExtensions.contains(ext) {
                    let file = FileManager.default.temporaryDirectory
                        .appendingPathComponent("haven-paste-\(UUID().uuidString)")
                        .appendingPathExtension(ext)
                    guard (try? FileManager.default.moveItem(at: downloaded, to: file)) != nil else {
                        error = "Failed to download media from URL"
                        return
                    }
                    let thumbnail = await generateVideoThumbnail(url: file)
                    appendAttachment(Attachment(data: nil, fileURL: file, type: type ?? .mpeg4Movie, thumbnail: thumbnail))
                } else {
                    guard let data = try? Data(contentsOf: downloaded) else {
                        error = "Failed to download media from URL"
                        return
                    }
                    appendAttachment(Attachment(data: data, fileURL: nil, type: type ?? .jpeg))
                }
                failed = false
            }
        }
    }
}
