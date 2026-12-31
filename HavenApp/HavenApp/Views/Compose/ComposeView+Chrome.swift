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
    #if os(macOS)
    var header: some View {
        HStack {
            Button("Cancel") { handleCancelTapped() }
                .buttonStyle(.plain)
                .foregroundColor(.secondary)

            if !draftService.draftsForActiveAccount.isEmpty && draftId == nil {
                Button {
                    showingDraftPicker = true
                } label: {
                    Image(systemName: "doc.text")
                        .font(.appSystem(size: 14, weight: .semibold))
                        .foregroundColor(.accentText)
                        .draftCountBadge(draftService.draftsForActiveAccount.count, ringColor: .platformControlBackground)
                }
                .buttonStyle(.plain)
            }

            Spacer()

            Text(effectiveReplyTo != nil ? "Reply" : effectiveQuoteTo != nil ? "Quote" : "New Note")
                .font(.appHeadline)
            
            Spacer()

            macPreviewButton

            Button("Post") { postNote() }
                .buttonStyle(.borderedProminent)
                .tint(Color.havenPurple)
                .disabled((content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty) || isPosting)
        }
        .padding()
        .background(Color.platformControlBackground.opacity(0.5))
    }
    #endif

    var isAttachmentLimitReached: Bool { attachments.count >= Self.maxAttachments }

    /// `PhotosPicker` has no "pick nothing" state, so this floors at 1; the
    /// picker is disabled at the limit and `appendAttachment` is the backstop.
    var remainingAttachmentSlots: Int {
        max(1, Self.maxAttachments - attachments.count)
    }

    var footer: some View {
        return Group {
            // Posting/uploading left the attachment buttons enabled in the
            // layout, so the status text had to squeeze into whatever space
            // five buttons and a collapsed Spacer left it -- on iPhone that
            // was ~0, and the text landed pinned against the GIF button
            // instead of reading cleanly. Swapping the whole row for a
            // dedicated status row keeps it from crowding at all.
            if isUploading {
                footerStatus(text: uploadsStatusText)
            } else if isPosting && signer.isRetryingSign {
                // The signer missed the request (a phone signer asleep): it
                // is asked again for a few minutes; the person can stop.
                HStack(spacing: 8) {
                    footerStatus(text: "Still trying your signer…")
                    Button("Cancel") { signer.cancelSignerRetries() }
                        .font(.appSystem(size: 13, weight: .semibold))
                        .frame(minHeight: 44)
                        .accessibilityHint("Stops asking your signer. Your note stays here.")
                }
            } else if isPosting {
                footerStatus(text: "Posting note...")
            } else {
                // Four buttons: Photo/Video, Magic paste, GIF, Meme. "Pick
                // from your media" (the relay's own files) used to be a fifth
                // button at the far end; it is now the Photo/Video button's
                // long-press (right-click on Mac) menu.
                HStack(spacing: 12) {
                    photoVideoButton

                    Button(action: handlePasteFromClipboard) {
                        Group {
                            if isPastingVideo {
                                ProgressView().controlSize(.small)
                            } else {
                                Image("MagicPaste")
                                    .resizable()
                                    .frame(width: 20, height: 20)
                            }
                        }
                        .footerCircle(dimmed: isAttachmentLimitReached)
                    }
                    .buttonStyle(.plain)
                    .disabled(isAttachmentLimitReached || isPastingVideo)
                    .help("Paste media from the clipboard")
                    .accessibilityLabel("Magic paste")

                    // Hidden when no GIF source is available in this build (no nostr.build
                    // key): never show a picker that finds nothing.
                    if !GifSource.available.isEmpty {
                        Button(action: { showingGifPicker = true }) {
                            Group {
                                if isFetchingGif {
                                    ProgressView().controlSize(.small)
                                } else {
                                    // Fixed size: squeezed into the 20 pt
                                    // frame, a scaled app font cut it to
                                    // "…", which read as a 3-dot menu button.
                                    Text("GIF")
                                        .font(.system(size: 12, weight: .heavy))
                                        .lineLimit(1)
                                        .fixedSize()
                                }
                            }
                            .frame(width: 20, height: 20)
                            .footerCircle(dimmed: isAttachmentLimitReached)
                        }
                        .buttonStyle(.plain)
                        .disabled(isAttachmentLimitReached || isFetchingGif)
                        .help("Search GIFs from nostr.build")
                        .accessibilityLabel("GIF")
                    }

                    Button(action: { showingMemeEditor = true }) {
                        Image(systemName: "text.below.photo")
                            .font(.appSystem(size: 17, weight: .semibold))
                            .frame(width: 20, height: 20)
                            .footerCircle(dimmed: isAttachmentLimitReached)
                    }
                    .buttonStyle(.plain)
                    .disabled(isAttachmentLimitReached)
                    .help("Make a meme")
                    .accessibilityLabel("Meme")
                    .accessibilityHint("Write text on a meme template and attach it")

                    Spacer()

                    // Your media (Blossom) keeps its own button on the right.
                    Button(action: { showBlossomPicker = true }) {
                        Image(systemName: "camera.macro")
                            .font(.appSystem(size: 17, weight: .semibold))
                            .frame(width: 20, height: 20)
                            .footerCircle(dimmed: isAttachmentLimitReached)
                    }
                    .buttonStyle(.plain)
                    .disabled(isAttachmentLimitReached)
                    .help("Pick from your media")
                    .accessibilityLabel("Your media")
                }
            }
        }
        .plainRefBar(text: $note.text, isShown: !isPosting && (!showingPreview || showsPreviewBeside))
        .padding()
        .background(Color.platformControlBackground)
        .onChange(of: selectedItems) { _, _ in loadSelectedItems() }
        .photosPicker(isPresented: $showingMediaPicker, selection: $selectedItems,
                      maxSelectionCount: remainingAttachmentSlots, selectionBehavior: .ordered,
                      matching: .any(of: [.images, .videos]))
        .sheet(isPresented: $showingMemeEditor) {
            MemePickerSheet { meme in attachMeme(meme) }
        }
    }

    /// One picker for photos and videos. A tap opens it; a long press (a
    /// right-click on Mac) also offers the media already on your servers,
    /// which had its own button before the bar was cut to four.
    private var photoVideoButton: some View {
        Menu {
            Button { showingMediaPicker = true } label: {
                Label("Photos & Videos", systemImage: "photo.on.rectangle.angled")
            }
            Button { showBlossomPicker = true } label: {
                Label("From Your Media", systemImage: "camera.macro")
            }
        } label: {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.appSystem(size: 17, weight: .semibold))
                .frame(width: 20, height: 20)
                .footerCircle(dimmed: isAttachmentLimitReached)
        } primaryAction: {
            showingMediaPicker = true
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(isAttachmentLimitReached)
        .help("Add photos or videos (hold for your media)")
        .accessibilityLabel("Photo or video")
        .accessibilityHint("Hold for media already on your servers")
    }

    /// Post is waiting on uploads still going.
    private var uploadsStatusText: String {
        let open = note.unfinishedUploads
        let pct = Int(note.unfinishedProgress * 100)
        if note.picks.open > 0 { return "Loading your media..." }
        if open == 0 { return "Finishing uploads..." }
        if let progress = note.compressingProgress { return "Compressing video… \(Int(progress * 100))%" }
        return open == 1 ? "Finishing 1 upload - \(pct)%..." : "Finishing \(open) uploads - \(pct)%..."
    }

    private func footerStatus(text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text)
                .font(.appSystem(size: 13, weight: .medium))
                .foregroundColor(.secondary)
                .lineLimit(1)
            Spacer()
        }
        .frame(minHeight: 44)
    }
    
    func replyHeader(parent: FeedNote) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 0) {
                AvatarView(url: nostrService.profiles[parent.pubkey]?.pictureURL, pubkey: parent.pubkey, size: 32)
                
                Rectangle()
                    .fill(Color.havenPurple.opacity(0.3))
                    .frame(width: 2)
                    .frame(maxHeight: .infinity)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Replying to \(nostrService.profiles[parent.pubkey]?.bestName ?? String(parent.pubkey.prefix(8)))...")
                    .font(.appSystem(size: 13, weight: .bold))
                    .foregroundColor(.secondary)
                
                // Same treatment the note gets everywhere else it is shown —
                // FeedView, QuotedNoteView. Raw `parent.content` printed the
                // `nostr:nevent1…` of a quoted note, bare media URLs and raw
                // npubs into the preview, so replying to a quote-post buried
                // the actual words under a wall of bech32.
                // Blank lines squeezed out, or they use up the three lines.
                let parentPreview = NostrContentFormatter.format(CondensedText.squeezeBlankLines(parent.content),
                                                                 mediaURLs: parent.mediaURLs)
                // A note that is nothing but a quote strips to empty; the
                // "Replying to …" line above already carries the context, so
                // an empty row with padding is worse than no row.
                if !parentPreview.characters.isEmpty {
                    Text(parentPreview)
                        .font(.appSystem(size: 13, weight: .regular))
                        .foregroundColor(.secondary.opacity(0.7))
                        .lineLimit(3)
                        .padding(.bottom, 4)
                }

            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.havenPurple.opacity(0.05))
        .cornerRadius(12)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.havenPurple.opacity(0.15), lineWidth: 1)
        )
    }
    
    var attachmentGrid: some View {
        // Up to 112 so a video can play in its tile, but never so big that
        // the cap of 4 needs a sideways scroll on a phone (16 + 3×8 + 16).
        let fitsFour = (composerWidth - 56) / CGFloat(Self.maxAttachments)
        let side: CGFloat = composerWidth > 0 ? min(112, max(72, fitsFour.rounded(.down))) : 112
        return VStack(alignment: .leading, spacing: 0) {
            attachmentStrip(side: side)
            if let progress = note.compressingProgress {
                Text("Compressing video… \(Int(progress * 100))%")
                    .font(.appSystem(size: 12, weight: .medium))
                    .monospacedDigit()
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 6)
                    .accessibilityAddTraits(.updatesFrequently)
            }
        }
        // Closing the composer (or posting, which closes it) stops playback.
        .onDisappear { tilePlayback.stop() }
    }

    /// The media organizer: every attachment in post order. Drag a tile to
    /// reorder (long-press on touch, click-drag with a mouse), or use Move
    /// left / Move right from the context menu, VoiceOver or ⌥← / ⌥→. The
    /// order shown is the order that posts (`ComposerNote.postOrder`).
    private func attachmentStrip(side: CGFloat) -> some View {
        let ordered = note.postOrder
        return ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(Array(ordered.enumerated()), id: \.element.id) { index, attachment in
                    ComposeAttachmentTile(
                        attachment: attachment,
                        position: index + 1,
                        count: ordered.count,
                        side: side,
                        playback: tilePlayback,
                        onRemove: {
                            tilePlayback.stop(attachment.id)
                            withdraw(attachment.id)
                        },
                        onRetry: { startUpload(for: attachment.id) },
                        onMove: { delta in moveAttachment(attachment.id, by: delta) },
                        onMoveToCaret: attachment.upload == .hosted ? { note.moveToCaret(attachment.id) } : nil
                    )
                    .overlay(alignment: .leading) {
                        if stripDropSlot == index { insertionMarker(height: side).offset(x: -5) }
                    }
                    .dropDestination(for: ComposeAttachmentDrag.self) { items, _ in
                        dropAttachment(items.first, at: index)
                    } isTargeted: { targeted in
                        trackDropSlot(index, targeted: targeted)
                    }
                    .focusable()
                    .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
                        guard press.modifiers.contains(.option) else { return .ignored }
                        moveAttachment(attachment.id, by: press.key == .leftArrow ? -1 : 1)
                        return .handled
                    }
                }
                // After the last tile: a drop here moves the item to the end.
                Color.clear
                    .frame(width: 24, height: side)
                    .contentShape(Rectangle())
                    .overlay(alignment: .leading) {
                        if stripDropSlot == ordered.count { insertionMarker(height: side) }
                    }
                    .dropDestination(for: ComposeAttachmentDrag.self) { items, _ in
                        dropAttachment(items.first, at: ordered.count)
                    } isTargeted: { targeted in
                        trackDropSlot(ordered.count, targeted: targeted)
                    }
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .animation(Motion.moving(Motion.toggle), value: ordered.map(\.id))
        }
        .frame(height: side + 16)
        .overlay(alignment: .top) { Divider() }
    }

    /// Where a dragged tile will land: a bar in the gap before the slot.
    private func insertionMarker(height: CGFloat) -> some View {
        Capsule()
            .fill(Color.havenPurple)
            .frame(width: 3, height: height)
            .allowsHitTesting(false)
            .transition(.opacity)
    }

    private func trackDropSlot(_ slot: Int, targeted: Bool) {
        if targeted { stripDropSlot = slot } else if stripDropSlot == slot { stripDropSlot = nil }
    }

    /// Moves the dragged attachment into the gap before `slot` (0...count).
    /// `slot` is the gap the marker showed. Where the tile is now is read from
    /// the live order, not the one captured when the strip was drawn.
    private func dropAttachment(_ item: ComposeAttachmentDrag?, at slot: Int) -> Bool {
        stripDropSlot = nil
        let ordered = note.postOrder
        guard let item, let from = ordered.firstIndex(where: { $0.id == item.id }) else { return false }
        // Dropped back where it was.
        if slot == from || slot == from + 1 { return true }
        tilePlayback.stop()
        note.move(fromOffsets: IndexSet(integer: from), toOffset: min(slot, ordered.count))
        AccessibilityNotification.Announcement("\(attachmentKind(ordered[from])) moved to position \(slot > from ? slot : slot + 1)").post()
        return true
    }

    /// Move left (-1) or right (+1) by one place.
    private func moveAttachment(_ id: UUID, by delta: Int) {
        let ordered = note.postOrder
        guard let index = ordered.firstIndex(where: { $0.id == id }) else { return }
        let target = index + delta
        guard target >= 0, target < ordered.count else { return }
        tilePlayback.stop()
        // Array.move semantics: the offset is the gap before which it lands.
        note.move(fromOffsets: IndexSet(integer: index), toOffset: delta < 0 ? target : target + 1)
        AccessibilityNotification.Announcement("\(attachmentKind(ordered[index])) moved to position \(target + 1)").post()
    }

    private func attachmentKind(_ attachment: Attachment) -> String {
        attachment.isVideo ? "Video" : attachment.type.conforms(to: .audio) ? "Audio" : "Photo"
    }
}

private extension View {
    /// The footer's round button: purple glyph on a light purple disc, faded
    /// at the attachment limit. Every button is the same 40 pt circle.
    func footerCircle(dimmed: Bool) -> some View {
        let purple = Color.havenPurple
        return self
            .foregroundColor(dimmed ? purple.opacity(0.3) : purple)
            .padding(10)
            .background(purple.opacity(0.1))
            .clipShape(Circle())
    }
}
