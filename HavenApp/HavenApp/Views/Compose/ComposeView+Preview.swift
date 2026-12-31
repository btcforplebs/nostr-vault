import SwiftUI

/// The live preview of the note. On a phone the keyboard owns the bottom
/// half, so writing and the preview take turns (one button beside Post) rather
/// than sharing the screen; an iPad sheet wide enough shows the preview beside
/// the editor. The Mac takes turns too (ComposeView+MacPreview).
extension ComposeView {
    /// Wide enough for the editor and the preview side by side.
    static let sideBySideWidth: CGFloat = 700

    var showsPreviewBeside: Bool {
        #if os(macOS)
        return false
        #else
        return composerWidth >= Self.sideBySideWidth
        #endif
    }

    /// The text as it will be published: mentions as `nostr:` references,
    /// and each hosted link the author did not place added at the end.
    func publishedText() -> String {
        let hosted = attachments.filter { $0.upload == .hosted }.compactMap { $0.url?.absoluteString }
        return ComposerPlacement.withUnplacedLinks(convertMentionsToNostr(content), links: hosted)
    }

    /// The note as the feed would draw it now. nil while there is nothing to show.
    func makePreviewNote() -> FeedNote? {
        var text = publishedText()
        // A reply previews as one: the same reply tags and kind Post signs, so
        // the row shows "reply to Name", the reply edge and the parent above.
        let reply = replyTagsAndKind(relayHint: ConfigService.shared.config.replyRelayHint)
        var tags = reply.tags
        for pubkey in taggedPubkeys where !tags.contains(where: { $0.count > 1 && $0[0] == "p" && $0[1] == pubkey }) {
            tags.append(["p", pubkey])
        }
        if let quoted = effectiveQuoteTo {
            text += "\nnostr:\(quoted.nevent)"
            tags.append(["q", quoted.id, configService.config.publicRelayHint, quoted.pubkey])
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        // A pasted note1/nevent: its author's relays are where the preview
        // looks for it (the feed's own lookup), and the post tags it.
        for pointer in QuoteReference.eventPointers(in: text) { FeedService.shared.rememberHints(pointer) }
        let pasted = QuoteReference.noteQuoteTags(in: text, relayHint: configService.config.publicRelayHint) {
            FeedService.shared.findNote(id: $0)?.pubkey
        }
        for tag in pasted where !tags.contains(where: { $0.count >= 2 && $0[0] == tag[0] && $0[1] == tag[1] }) {
            tags.append(tag)
        }
        tags.append(contentsOf: LiveStreamShare.quoteTags(in: text, relayHint: configService.config.publicRelayHint))
        tags.append(contentsOf: SongShare.quoteTags(in: text, relayHint: configService.config.publicRelayHint))
        tags.append(contentsOf: customEmojiTags(for: text))
        tags.append(contentsOf: NoteTagging.hashtagTags(in: text))
        tags.append(contentsOf: NoteTagging.imetaTags(for: mediaDescriptors(in: text)))
        return FeedNote(
            id: "compose-preview",
            pubkey: configService.activeAccountHexPubkey,
            content: text,
            createdAt: Date(),
            tags: tags,
            kind: reply.kind
        )
    }

    /// NIP-92 descriptors for the hosted attachments, in content order.
    func mediaDescriptors(in text: String) -> [NoteTagging.MediaDescriptor] {
        let hosted = attachments.filter { $0.upload == .hosted && $0.url != nil }
        return ComposerPlacement.contentOrder(hosted, link: { $0.url?.absoluteString ?? "" }, in: text).map(\.descriptor)
    }

    /// Builds the preview from the text as it is now.
    func drawPreview() {
        previewDrawnAt = Date()
        previewNote = makePreviewNote()
    }

    /// What changes the preview. Redrawn at most once per PreviewThrottle.window while you type.
    var previewKey: String {
        let media = attachments.map { "\($0.id)\($0.upload)" }.joined(separator: ",")
        return "\(content)|\(media)|\(effectiveQuoteTo?.id ?? "")"
    }

    var previewPane: some View {
        ComposeNotePreview(
            note: previewNote,
            // The pinned note above already shows the parent.
            showParent: !pinsAnsweredNote,
            uploadingCount: attachments.filter { !$0.upload.isFinished || $0.upload == .savedOnDevice }.count
        )
        .environmentObject(nostrService)
        .task(id: previewKey) {
            // Live, but not every keystroke: the row lays out links and media.
            // A throttle (PreviewThrottle), so it keeps up while you type.
            let wait = PreviewThrottle.wait(lastDrawAt: previewDrawnAt, now: Date())
            if previewNote != nil, wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            guard !Task.isCancelled else { return }
            drawPreview()
        }
    }

    #if os(iOS)
    /// One Preview button in the title bar. Tapping it shows the note as it
    /// will post; tapping it again (now "Edit") goes back to typing. It sits
    /// beside Post, so the bar holds Cancel and drafts on the left and
    /// Preview and Post on the right without overlapping on a phone.
    var previewButton: some View {
        Button {
            // Built before the pane shows, so a reopen never shows the text
            // from the last time it was open.
            if !showingPreview { drawPreview() }
            showingPreview.toggle()
            isEditorFocused = !showingPreview
        } label: {
            Text(showingPreview ? "Edit" : "Preview")
                .fontWeight(.semibold)
                .foregroundColor(.accentText)
                .lineLimit(1)
                .fixedSize()
        }
        .accessibilityLabel(showingPreview ? "Edit note" : "Preview note")
    }
    #endif
}

extension ComposeView.Attachment {
    var isVideo: Bool { type.conforms(to: .movie) || type.conforms(to: .video) }

    /// This attachment's NIP-92 `imeta` description once it is hosted.
    var descriptor: NoteTagging.MediaDescriptor {
        NoteTagging.MediaDescriptor(
            url: url?.absoluteString ?? "",
            mimeType: type.preferredMIMEType ?? "application/octet-stream",
            sha256: sha256,
            pixelWidth: pixelSize.map { Int($0.width.rounded()) },
            pixelHeight: pixelSize.map { Int($0.height.rounded()) },
            alt: nil,
            byteCount: byteCount
        )
    }
}
