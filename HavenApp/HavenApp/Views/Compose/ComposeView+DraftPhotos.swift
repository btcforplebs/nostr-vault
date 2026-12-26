import SwiftUI
import UniformTypeIdentifiers

/// A saved draft keeps its photos and videos. One already on a public server
/// is in the draft's text as its link, with an `imeta` tag beside it; one that
/// isn't there yet is copied next to the draft (`DraftPhotoStore`) and goes up
/// again when the draft is opened.
extension ComposeView {
    /// Saves the note and its photos on this device, under the draft's id.
    /// False when a photo could not be kept.
    @MainActor
    @discardableResult
    func keepDraft(durable: Bool, author: String?) -> Bool {
        let id = draftId ?? UUID().uuidString
        if draftId == nil { draftId = id }
        let text = publishedText()
        DraftService.shared.saveDraftLocally(
            draftId: id,
            content: text,
            replyTo: effectiveReplyTo,
            quoteTo: effectiveQuoteTo,
            taggedPubkeys: taggedPubkeys,
            targetRelays: effectiveTargetRelays,
            authorPubkey: author,
            media: NoteTagging.imetaTags(for: mediaDescriptors(in: text)),
            durable: durable
        )
        let account = author ?? nostrService.activeHexPubkey
        return DraftPhotoStore.shared.save(photosWithoutLink(), draftId: id, account: account)
    }

    /// The composer went away without Cancel (a swipe down on iPhone): the
    /// draft its typing saved keeps the photos too. After Post, Cancel, Save
    /// Draft or Discard there is nothing left to do.
    @MainActor
    func keepDraftIfSwipedAway() {
        guard !note.handedOff, !note.cancelled, !isPosting else { return }
        // Also when the last photo was taken out of an opened draft.
        let hadPhotos = draftId.map { !DraftPhotoStore.shared.photos(draftId: $0).isEmpty } ?? false
        guard !attachments.isEmpty || (hadPhotos && !content.isEmpty) else { return }
        keepDraft(durable: false, author: draftAuthorHex)
    }

    /// What is attached but not on a public server, in the order it posts.
    @MainActor
    private func photosWithoutLink() -> [(photo: DraftPhoto, source: DraftPhotoStore.Source)] {
        note.postOrder.filter { $0.upload != .hosted }.map { attachment in
            // Counted in the text as it is saved: "@name" is longer there.
            let offset = note.anchors[attachment.id].map { anchor in
                let before = String(decoding: Array(content.utf16.prefix(anchor)), as: UTF16.self)
                return convertMentionsToNostr(before).utf16.count
            }
            var photo = DraftPhoto(id: attachment.id, type: attachment.type.identifier, offset: offset)
            if let data = attachment.data { return (photo, .data(data)) }
            if let file = attachment.fileURL { return (photo, .file(file)) }
            photo.vaultFile = attachment.relayBlobFile?.lastPathComponent
            photo.link = attachment.url?.absoluteString
            return (photo, .none)
        }
    }

    /// Brings a draft's photos back as attachments, each where it was.
    @MainActor
    func restorePhotos(of draft: Draft) {
        restoreEditedMedia(PendingPostEdit.media(fromTags: draft.tags, in: draft.content))
        var missing = false
        for (photo, file) in DraftPhotoStore.shared.photos(draftId: draft.id) {
            guard let attachment = attachment(for: photo, file: file) else {
                missing = true
                continue
            }
            // Past the limit of four if need be: a photo left out here would
            // be gone from the draft at the next save.
            attachments.append(attachment)
            note.anchors[attachment.id] = photo.offset.map { offset in
                let before = String(decoding: Array(draft.content.utf16.prefix(offset)), as: UTF16.self)
                return min(convertNostrToMentions(before).utf16.count, content.utf16.count)
            } ?? content.utf16.count
            startUpload(for: attachment.id)
        }
        if missing { error = "A photo or video in this draft is no longer on this device." }
    }

    @MainActor
    private func attachment(for photo: DraftPhoto, file: URL?) -> Attachment? {
        let type = UTType(photo.type) ?? .image
        if let name = photo.vaultFile {
            let blob = configService.relayDataDir
                .appendingPathComponent(configService.config.blossomPath)
                .appendingPathComponent((name as NSString).lastPathComponent)
            guard FileManager.default.fileExists(atPath: blob.path) else { return nil }
            return Attachment(data: nil, fileURL: nil, type: type, url: photo.link.flatMap { URL(string: $0) },
                              isUploaded: photo.link != nil, relayBlobFile: blob, pickedFromVault: true)
        }
        guard let file else { return nil }
        guard type.conforms(to: .movie) || type.conforms(to: .video) else {
            return (try? Data(contentsOf: file)).map { Attachment(data: $0, fileURL: nil, type: type) }
        }
        // The composer deletes its videos when it closes, so it gets its own copy.
        let copy = FileManager.default.temporaryDirectory
            .appendingPathComponent("haven-upload-\(UUID().uuidString)")
            .appendingPathExtension(type.preferredFilenameExtension ?? "mp4")
        guard (try? FileManager.default.copyItem(at: file, to: copy)) != nil else { return nil }
        let attachment = Attachment(data: nil, fileURL: copy, type: type)
        let id = attachment.id
        Task { @MainActor in
            let thumbnail = await generateVideoThumbnail(url: copy)
            note.update(id) { $0.thumbnail = thumbnail }
        }
        return attachment
    }
}
