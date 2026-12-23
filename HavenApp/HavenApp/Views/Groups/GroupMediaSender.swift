import Foundation

/// Sends a group message with photos and videos (group chat fixes, plan §4):
/// each item is uploaded in the clear through the post upload
/// (`ModePostPublisher`; a NIP-29 group is not end-to-end encrypted), a vault
/// item is already hosted and goes as its link (`ChatHostedMedia`), and then
/// ONE kind 9 goes out: the words, each link on its own line, and a NIP-92
/// `imeta` per item. Photos are prepared like a DM photo (location dropped,
/// GIF frames kept); videos get the feed's export. Links carry their file
/// extension, as Android's GroupPhotoUpload does.
@MainActor
struct GroupMediaSender {
    let ref: GroupRef
    /// The account that tapped Send: nothing uploads or goes out as another (ChatSendLock).
    let lock: ChatSendLock

    struct Outcome {
        /// Items that couldn't be uploaded, with why. If any, nothing was sent.
        var failed: [DMPickedMedia.ID: String] = [:]
        /// Why the message didn't go (after every upload worked); nil when it went.
        var sendError: String?
    }

    func send(_ items: [DMPickedMedia], text: String, extraTags: [[String]] = [],
              stage: (String?) -> Void) async -> Outcome {
        var outcome = Outcome()
        var links: [URL] = []
        var imetas: [[String]] = []
        let groups = GroupService.shared
        let run = await ChatSendRun.each(items, mayGo: { groups.mayGo(lock) }) { index, item in
            // "Uploading", as web and Android say in group chats.
            stage(items.count > 1 ? "Uploading \(index + 1) of \(items.count)…" : nil)
            let (url, imeta) = try await upload(item)
            links.append(url)
            imetas.append(imeta)
        }
        stage(nil)
        // The account changed: the chat keeps it all (GroupChatView).
        guard run.stoppedAt == nil else {
            outcome.sendError = ChatAccountChanged.message
            return outcome
        }
        for (index, error) in run.failed { outcome.failed[items[index].id] = error.localizedDescription }
        guard outcome.failed.isEmpty else { return outcome }
        outcome.sendError = await groups.send(GroupPhoto.content(text: text, links: links), to: ref,
                                              extraTags: imetas + extraTags, lock: lock)
        return outcome
    }

    private func upload(_ item: DMPickedMedia) async throws -> (URL, [String]) {
        let config = ConfigService.shared, nostr = NostrService.shared
        switch item.source {
        case .hosted(let hosted):
            let url = try await hosted.publicURL(configService: config, nostrService: nostr)
            return (url, hosted.imeta(url: url))
        case .video(let video):
            let clip = try await video.compressed()
            defer { try? FileManager.default.removeItem(at: clip) }
            let size = await MediaDim.ofVideo(at: clip)
            try GroupService.shared.check(lock)
            let blob = try await ModePostPublisher.upload(fileURL: clip, mimeType: "video/mp4",
                                                          configService: config, nostrService: nostr)
            let url = GroupPhoto.link(blob.url, mime: "video/mp4")
            return (url, GroupPhoto.imeta(url: url, mime: "video/mp4", sha256: blob.sha256, byteCount: blob.byteCount,
                                          width: size?.width, height: size?.height))
        case .pickedPhoto, .photoData:
            let photo = try await item.preparedPhoto()
            try GroupService.shared.check(lock)
            let blob = try await ModePostPublisher.upload(data: photo.data, mimeType: photo.mimeType,
                                                          configService: config, nostrService: nostr)
            let size = MediaDim.ofImage(photo.data)
            let url = GroupPhoto.link(blob.url, mime: photo.mimeType)
            return (url, GroupPhoto.imeta(url: url, mime: photo.mimeType, sha256: blob.sha256, byteCount: blob.byteCount,
                                          width: size?.width, height: size?.height))
        }
    }
}
