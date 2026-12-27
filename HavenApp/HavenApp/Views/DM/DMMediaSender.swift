import Foundation

/// Sends the photos and videos of one DM. In a NIP-17 chat each goes locked as
/// its own kind 15 file message (DMFile): encrypted here, only ciphertext
/// uploaded, the key inside the sealed message. Over NIP-04 there is no file
/// message, so the one item is uploaded and its link goes in the text.
@MainActor
struct DMMediaSender {
    let dmService: DMService
    let configService: ConfigService
    let nostrService: NostrService
    let to: String
    /// The account that tapped Send: nothing uploads or goes out as another (ChatSendLock).
    let lock: ChatSendLock
    /// The message this one answers (DMReply), for the first item of a reply with no words.
    var replyTo: String? = nil

    /// One item as a kind 15 stamped `stamp`. `stage` names what it is doing
    /// (compressing, sending a video), for the line above the message box.
    func sendLocked(_ item: DMPickedMedia, at stamp: Int64, stage: @escaping (String?) -> Void) async throws {
        if let hosted = item.hosted, hosted.isOnThisDeviceOnly {
            // From your vault but only on this device: it goes locked like a
            // picked file, so a private photo never lands on a public server.
            stage(hosted.isVideo ? "Sending video…" : nil)
            let plain = try await hosted.localBytes(configService: configService, nostrService: nostrService)
            if hosted.isVideo {
                guard DMFile.videoFits(byteCount: plain.count) else { throw DMFileTransfer.TransferError.videoTooLarge(plain.count) }
            } else if plain.count > DMFile.maxFileBytes {
                throw DMFileTransfer.TransferError.tooLarge
            }
            let enc = try await Task.detached(priority: .userInitiated) { try DMFile.encrypt(plain) }.value
            let dim = hosted.isVideo ? nil : MediaDim.ofImage(plain)
            try await upload(plain, enc, mime: hosted.mime, dim: MediaDim.string(dim),
                             at: stamp)
            return
        }
        if let hosted = item.hosted {
            // From your vault and already on a public server: its link goes as a message of its own.
            stage(nil)
            try dmService.check(lock)
            let url = try await hosted.publicURL(configService: configService, nostrService: nostrService)
            try await dmService.sendDM(content: url.absoluteString, to: to, at: stamp, replyTo: replyTo, lock: lock)
            return
        }
        if case .video(let video) = item.source {
            // Compressed with the feed's export, then sealed and hashed off the main thread (up to 100 MB).
            stage("Compressing video…")
            let clip = try await video.compressed()
            defer { try? FileManager.default.removeItem(at: clip) }
            let size = (try? FileManager.default.attributesOfItem(atPath: clip.path))?[.size] as? Int ?? 0
            guard DMFile.videoFits(byteCount: size) else { throw DMFileTransfer.TransferError.videoTooLarge(size) }
            let plain = try Data(contentsOf: clip)
            let dim = await MediaDim.ofVideo(at: clip)
            stage("Sending video (\(DMFileTransfer.megabytes(plain.count)))…")
            let enc = try await Task.detached(priority: .userInitiated) { try DMFile.encrypt(plain) }.value
            try await upload(plain, enc, mime: "video/mp4", dim: MediaDim.string(dim),
                             at: stamp)
            return
        }
        stage(nil)
        let photo = try await item.preparedPhoto()
        let enc = try DMFile.encrypt(photo.data)
        let dim = MediaDim.ofImage(photo.data)
        try await upload(photo.data, enc, mime: photo.mimeType,
                         dim: MediaDim.string(dim), at: stamp)
    }

    /// `dim`: the photo's or video's "WxH" (MediaDim) for the kind 15's dim tag, nil when unknown.
    private func upload(_ plain: Data, _ enc: DMFile.Encrypted, mime: String, dim: String?, at stamp: Int64) async throws {
        // Reading, compressing and sealing can take a while: asked again before anything leaves.
        try dmService.check(lock)
        let url = try await DMFileTransfer.upload(enc, configService: configService, nostrService: nostrService)
        try dmService.check(lock)
        DMFileTransfer.keep(plain, for: DMFile.Sealed(url: url, key: enc.key, nonce: enc.nonce, x: enc.x,
                                                      ox: enc.ox, mime: mime))
        try await dmService.sendDMFile(url: url, encrypted: enc, mime: mime, dim: dim, to: to, at: stamp,
                                       replyTo: replyTo, lock: lock)
    }

    /// NIP-04: the item goes up through the same upload as a post's media and
    /// the link it gets is what the message carries.
    func legacyLink(_ item: DMPickedMedia) async throws -> URL {
        try dmService.check(lock)
        if let hosted = item.hosted {
            return try await hosted.publicURL(configService: configService, nostrService: nostrService)
        }
        if case .video(let video) = item.source {
            let url = try await ModePostPublisher.upload(
                fileURL: video.file, mimeType: video.mimeType,
                configService: configService, nostrService: nostrService).url
            return DMAttachment.videoLink(url, extension: video.fileExtension)
        }
        let photo = try await item.preparedPhoto()
        try dmService.check(lock)
        return try await ModePostPublisher.upload(
            data: photo.data, mimeType: photo.mimeType,
            configService: configService, nostrService: nostrService).url
    }
}
