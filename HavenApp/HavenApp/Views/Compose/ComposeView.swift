import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import CryptoKit
import AVFoundation
import ImageIO
#if canImport(UIKit)
import UIKit
#endif

extension View {
    /// Overlays a small numbered badge on the top-trailing corner, matching the
    /// unread-dot treatment used for conversation rows elsewhere in the app
    /// (see DMInboxView) but with a count instead of a plain dot.
    func draftCountBadge(_ count: Int, ringColor: Color) -> some View {
        overlay(alignment: .topTrailing) {
            Text(count > 99 ? "99+" : "\(count)")
                .lineLimit(1)
                .fixedSize()
                .font(.appSystem(size: 10, weight: .bold))
                .foregroundColor(.onAccent)
                .padding(.horizontal, count > 9 ? 3 : 0)
                .frame(minWidth: 15, minHeight: 15)
                .background(Color.havenPurple, in: Capsule())
                .overlay(Capsule().stroke(ringColor, lineWidth: 1.5))
                .offset(x: 10, y: -8)
        }
    }
}

struct ComposeView: View {
    @Environment(\.dismiss) var dismiss
    var onDismiss: (() -> Void)? = nil
    @EnvironmentObject var nostrService: NostrService
    @EnvironmentObject var configService: ConfigService
    // Rebuilds the account menu once each account's picture is cached.
    @ObservedObject private var accountAvatars = AccountMenuAvatars.shared
    /// "Still trying your signer…" with Cancel while a post's sign is retried.
    @ObservedObject var signer = NIP46Service.shared
    @EnvironmentObject var relayManager: RelayProcessManager

    /// The text, the photos and their uploads (ComposerNote).
    @StateObject var note = ComposerNote()
    var content: String {
        get { note.text }
        nonmutating set { note.text = newValue }
    }
    var attachments: [Attachment] {
        get { note.attachments }
        nonmutating set { note.attachments = newValue }
    }
    @State var selectedItems: [PhotosPickerItem] = []
    /// Media is being dragged over the editor.
    @State private var isDropTargeted = false
    /// Post was tapped and is waiting for uploads still going.
    @State var isUploading = false
    @State var isPosting = false
    @State var error: String?
    /// The error is one a second Post can fix (the signer didn't answer):
    /// the alert offers Try Again, with the note still here.
    @State var errorOffersRetry = false
    @State var isEditorFocused = false
    /// Phone: the Preview side of the Write | Preview toggle is showing.
    @State var showingPreview = false
    /// The composer's width, which decides whether the preview fits beside the editor.
    @State var composerWidth: CGFloat = 0
    /// Mac: the pinned replied-to or quoted note's height (answeredNoteBar).
    @State var answeredNoteHeight: CGFloat = 0
    /// The replied-to or quoted note shown whole (ComposerAnsweredNote).
    @State var answeredNoteOpen = false
    /// What the preview draws, rebuilt a moment after each edit.
    @State var previewNote: FeedNote?
    /// When the preview was last built (PreviewThrottle).
    @State var previewDrawnAt = Date.distantPast

    // Blossom media picker state
    @State var showBlossomPicker = false
    @State var blossomMedia: [MediaItem] = []
    @State var isLoadingBlossomMedia = false

    // @mention state
    @State var mentionQuery: String? = nil          // nil = popup hidden
    @State var mentionResults: [FeedProfile] = []
    @State var taggedPubkeys: [String] = []         // hex pubkeys of tagged users
    @State var mentionStartOffset: Int? = nil       // char offset of the active `@`
    @State var mentionEndOffset: Int? = nil         // char offset of the caret (query end)
    // Maps an inserted display token (e.g. "@Alice") → hex pubkey. The editor shows
    // `@name` for readability; tokens are converted back to `nostr:npub…` at publish
    // and draft-save time so published notes stay interoperable.
    @State var mentionMap: [String: String] = [:]
    // Debounced NIP-50 relay search for mentioning people who aren't followed / cached.
    @State var mentionSearchTask: Task<Void, Never>? = nil

    // :emoji autocomplete (NIP-30), see ComposeView+Emoji.swift
    @State var emojiSuggestions: [CustomEmoji] = []
    @State var emojiQuery: ComposeEmoji.Query? = nil

    // Draft auto-save state
    @State var draftId: String? = nil
    @State var autoSaveTask: Task<Void, Never>? = nil
    @State var lastSavedContent: String = ""
    @State var showingDraftPicker = false
    @State var showingGifPicker = false
    /// The one Photo/Video picker (photos and videos together).
    @State var showingMediaPicker = false
    @State var showingMemeEditor = false
    @State var isFetchingGif = false
    /// A pasted video is copied to disk before it attaches (one from another
    /// device over Universal Clipboard is still in transit), and a pasted
    /// link is downloaded.
    @State var isPastingVideo = false
    @State var showingDiscardConfirm = false
    @StateObject var draftService = DraftService.shared

    /// The media strip's one player (only one item plays at a time).
    @StateObject var tilePlayback = ComposeTilePlayback()
    /// The gap a dragged tile would drop into (0...count), for the marker.
    @State var stripDropSlot: Int? = nil

    // Draft-loaded reply/quote context (overrides init-provided values)
    @State var draftReplyTo: FeedNote? = nil
    @State var draftQuoteTo: FeedNote? = nil
    /// A saved draft was picked: its reply/quote targets win, nil included.
    @State var draftLoaded = false
    /// The loaded draft's own "Posting only to…" relays (DraftRelays).
    @State var draftTargetRelays: [String]? = nil

    /// The editor's text size: 16 points scaled like `Font.appSystem(size: 16)`.
    static var editorFontSize: CGFloat {
        #if os(macOS)
        let mac = true
        #else
        let mac = false
        #endif
        return AppTypeScale.floored(16 * CGFloat(ConfigService.shared.config.textSizeScale), mac: mac)
    }

    var blossomService: BlossomService {
        BlossomService(configService: configService, nostrService: nostrService)
    }

    // Optional: for replies
    var replyTo: FeedNote?
    // Optional: for quote posts
    var quoteTo: FeedNote?

    /// Effective reply target: once a draft is loaded its value (nil included) wins.
    var effectiveReplyTo: FeedNote? { ComposerContext.effective(draftLoaded: draftLoaded, draft: draftReplyTo, composer: replyTo) }
    /// Effective quote target: once a draft is loaded its value (nil included) wins.
    var effectiveQuoteTo: FeedNote? { ComposerContext.effective(draftLoaded: draftLoaded, draft: draftQuoteTo, composer: quoteTo) }
    // Optional: pre-filled content (used when editing a pending post)
    var initialContent: String = ""
    // Optional: draft ID when restoring a saved draft
    var restoredDraftId: String? = nil
    /// Edit on a pending post: its hosted photos, reattached on appear.
    var restoredMedia: [PendingPostEdit.Media] = []
    /// Started from the Relays feed: the post goes to exactly these relays
    /// and nowhere else (StrictRelayPost). nil is the normal fan-out.
    var targetRelays: [String]? = nil
    var effectiveTargetRelays: [String]? { DraftRelays.effective(draft: draftTargetRelays, composer: targetRelays) }
    /// The account this note is for (npub), when it isn't simply whichever is
    /// active: a reply from a note opened as another account. nil = active.
    var postAs: String? = nil
    /// `postAs`, or the account made active since (the avatar menu, the
    /// account switcher, a notification tap). The typed text stays.
    @State var postAsPicked: String? = nil
    
    struct Attachment: Identifiable {
        let id = UUID()
        // At most one of `data` or `fileURL` is set. Images use `data` (small,
        // possibly transcoded); videos use `fileURL` so they stream from disk.
        // Neither is set for media already on the relay, picked from the
        // Blossom picker: that arrives with `url` set and `isUploaded` true.
        let data: Data?
        let fileURL: URL?
        var type: UTType
        var url: URL?
        var isUploaded: Bool = false
        var thumbnail: PlatformImage?
        /// For relay-picked media: the blob in the local Blossom directory,
        /// read for `imeta` dimensions and size, and sent up (as a copy) when
        /// its link opens for nobody else. Never deleted.
        var relayBlobFile: URL? = nil
        /// Just picked from the vault: its link is checked first (`VaultPick`).
        var pickedFromVault = false

        /// Where its upload has got to; it starts when the attachment is picked.
        var upload: ComposerUploadState = .waiting
        /// Filled in by the upload, for the note's `imeta` tag.
        var sha256: String?
        var pixelSize: CGSize?
        var byteCount: Int?
        /// The account whose key signed its upload (`UploadSigner`); nil when
        /// nothing was signed for it (picked from this device's relay).
        var signer: String?

        /// GIF or WebP bytes, which may hold more than one frame and so are
        /// previewed with `AnimatedThumbnail` rather than a still decode.
        var isAnimatable: Bool { type.conforms(to: .gif) || type.conforms(to: .webP) }
    }

    
    var body: some View {
        Group {
            #if os(macOS)
            composeContent
                .frame(minWidth: 560, idealWidth: 640, minHeight: 440, idealHeight: 560)
            #else
            // NavigationStack, not NavigationView: on iPad (regular width) a
            // single-root NavigationView renders as a collapsed split view,
            // leaving the reply sheet blank/squeezed in portrait.
            NavigationStack {
                composeContent
            }
            // While Post waits on a signer, a swipe can't take the note away
            // with the error still to come (meshign#33: a draft was lost).
            .interactiveDismissDisabled(isPosting)
            #endif
        }
    }

    private var composeContent: some View {
        VStack(spacing: 0) {
            #if os(macOS)
            header
            answeredNoteBar
            #endif

            if showsPreviewBeside {
                HStack(spacing: 0) {
                    editorScroll
                        .frame(maxWidth: .infinity)
                    Divider()
                    previewPane
                        .frame(maxWidth: .infinity)
                }
            } else if showingPreview {
                previewPane
            } else {
                editorScroll
            }

            // @mention popup — inline above footer so it stays visible above the keyboard
            if !showingPreview || showsPreviewBeside, mentionQuery != nil, !mentionResults.isEmpty {
                mentionPopup
            }

            // :emoji suggestions, docked the same way
            if !showingPreview || showsPreviewBeside, emojiQuery != nil, !emojiSuggestions.isEmpty {
                emojiPopup
            }

            // Attachments dock above the footer rather than sitting under the
            // text: below a 200pt editor they landed under the keyboard, so a
            // just-added photo needed a scroll to see and ate typing room.
            if !attachments.isEmpty {
                attachmentGrid
                UploadServersLink()
            }

            if let relays = effectiveTargetRelays {
                PostingOnlyToLine(relays: relays)
            }

            footer
        }
            .background(Color.platformSecondaryGroupedBackground)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { composerWidth = $0 }
            // Photos and videos dragged in from Photos, Files or Safari join the
            // note's attachments, the same as ones picked from the footer.
            .onDrop(of: DroppedMedia.acceptedTypes, isTargeted: $isDropTargeted) { providers in
                guard !isPosting, !isAttachmentLimitReached, !providers.isEmpty else { return false }
                Task { await attachDropped(providers) }
                return true
            }
            .dropTargetHighlight(isDropTargeted, cornerRadius: 0)
            #if os(iOS)
            .modifier(PastesClipboardImage(action: handlePasteFromClipboard))
            #endif
            // Cancel, Drafts, Preview and Post fill the bar: no title text (Reply/Quote/New Note stay for VoiceOver).
            .quietNavigationTitle(effectiveReplyTo != nil ? "Reply" : effectiveQuoteTo != nil ? "Quote" : "New Note")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                #if os(iOS)
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { handleCancelTapped() }
                }
                ToolbarItem(placement: .cancellationAction) {
                    if !draftService.draftsForActiveAccount.isEmpty && draftId == nil {
                        Button {
                            showingDraftPicker = true
                        } label: {
                            Image(systemName: "doc.text")
                                .font(.appSystem(size: 16, weight: .semibold))
                                .foregroundColor(.accentText)
                                .draftCountBadge(draftService.draftsForActiveAccount.count, ringColor: .platformSecondaryGroupedBackground)
                        }
                    }
                }
                if !showsPreviewBeside {
                    ToolbarItem(placement: .primaryAction) { previewButton }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Post") { postNote() }
                        .disabled((content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty) || isPosting)
                        .fontWeight(.bold)
                }
                #endif
            }
            .alert(errorOffersRetry ? "Not Posted" : "Error", isPresented: Binding<Bool>(
                get: { error != nil },
                set: { if !$0 { error = nil; errorOffersRetry = false } }
            )) {
                if errorOffersRetry {
                    Button("Try Again") {
                        error = nil
                        errorOffersRetry = false
                        postNote()
                    }
                    Button("Keep Editing", role: .cancel) { error = nil; errorOffersRetry = false }
                } else {
                    Button("OK") { error = nil }
                }
            } message: {
                if let error = error {
                    Text(error)
                }
            }
            .confirmationDialog(
                "Save this note as a draft?",
                isPresented: $showingDiscardConfirm,
                titleVisibility: .visible
            ) {
                Button("Save Draft") { saveDraftAndDismiss() }
                Button("Discard", role: .destructive) { discardDraftAndDismiss() }
                Button("Keep Editing", role: .cancel) { }
            } message: {
                if note.picks.open > 0 { Text("A photo or video is still loading and won't be in the draft yet.") }
            }
            // A switch while this is open (the account switcher, a
            // notification tap) moves the note to the new account: the typed
            // text stays, and the avatar and signer are the new account's.
            // Post still locks the account it signs with (postNote).
            .onChange(of: configService.config.activeAccountNpub) { previous, active in
                postAsPicked = PostingAccount.resolve(active: active, owner: configService.config.ownerNpub)
                #if os(macOS)
                // Mac: say which account Post now uses, as iPhone does (MAC-5).
                if let npub = PostingAccount.composerSwitchedTo(old: previous, new: active, owner: configService.config.ownerNpub),
                   let hex = Bech32.decode(npub)?.hexString {
                    AccountSwitchFlash.shared.show(hex: hex)
                }
                #endif
            }
            #if os(macOS)
            // iOS draws the bubble in its banner window; a Mac sheet draws its own.
            .overlay { AccountSwitchFlashLayer() }
            #endif
            .onAppear {
                note.picks.reopen()
                // A reply for another account's note: be that account before
                // anything is typed, so the avatar, the signer and a remote
                // signer's connection are all that account's.
                // Every note is locked to the account it was opened as, not
                // just replies (PostingAccount.composerAccount).
                if postAsPicked == nil {
                    postAsPicked = PostingAccount.composerAccount(postAs: postAs,
                                                                  active: configService.config.activeAccountNpub,
                                                                  owner: configService.config.ownerNpub)
                }
                if let npub = PostingAccount.switchTarget(postAs: postAsPicked,
                                                          active: configService.config.activeAccountNpub,
                                                          owner: configService.config.ownerNpub) {
                    configService.switchActiveAccount(to: npub)
                }
                // Start waking sleeping mirror hosts (e.g. the Mac relay) now,
                // so they're reachable by the time the user hits Post.
                Task { await blossomService.prewarmMirrors() }
                if !initialContent.isEmpty {
                    content = convertNostrToMentions(initialContent)
                }
                if !restoredMedia.isEmpty && attachments.isEmpty { restoreEditedMedia(restoredMedia) }
                if let restored = restoredDraftId {
                    draftId = restored
                    // Baseline must match the editor's display form (with @name mentions),
                    // not the canonical nostr: form, or the dirty check always fires and
                    // re-saves/re-syncs the draft on every open with no real edit.
                    lastSavedContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                Task { await draftService.fetchDrafts() }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    isEditorFocused = true
                }
            }
            .onDisappear {
                // performDismiss already handles auto-save cancellation and final save.
                keepDraftIfSwipedAway()
                note.picks.close()
                cleanupAttachmentTempFiles()
            }
            .sheet(isPresented: $showBlossomPicker) {
                BlossomMediaPickerSheet(
                    blossomMedia: $blossomMedia,
                    isLoading: $isLoadingBlossomMedia,
                    onSelect: { item in
                        attachRelayMedia(item)
                        showBlossomPicker = false
                    },
                    onAppearLoad: { loadBlossomMedia() }
                )
            }
            .sheet(isPresented: $showingGifPicker) {
                GifPickerSheet { item in attachGif(item) }
            }
            .sheet(isPresented: $showingDraftPicker) {
                DraftPickerView(
                    onSelect: { draft in
                        loadDraft(draft)
                    },
                    onDelete: { draft in
                        Task { await DraftService.shared.deleteDraft(id: draft.id) }
                    }
                )
            }
    }

    private var editorScroll: some View {
            ScrollView {
                VStack(spacing: 16) {
                    if !pinsAnsweredNote, let parent = effectiveReplyTo {
                        answeredCard(parent, role: .reply)
                    }

                    HStack(alignment: .top, spacing: 12) {
                        AvatarView(
                            url: nostrService.profiles[configService.activeAccountHexPubkey]?.pictureURL,
                            pubkey: configService.activeAccountHexPubkey,
                            size: 36
                        )
                        .contextMenu {
                            if configService.allAccountNpubs.count > 1 {
                                ForEach(configService.allAccountNpubs, id: \.self) { npub in
                                    let isOwner = npub == configService.config.ownerNpub
                                    let activeAccountNpub = configService.config.activeAccountNpub.trimmingCharacters(in: .whitespacesAndNewlines)
                                    let hex = Bech32.decode(npub)?.hexString ?? ""
                                    let profile = nostrService.profiles[hex]
                                    AccountMenuItem(
                                        npub: npub,
                                        name: profile?.bestName ?? (isOwner ? "Owner" : AccountSwitcherIdentity.shortNpub(npub)),
                                        pictureURL: profile?.pictureURL,
                                        isActive: activeAccountNpub.isEmpty ? isOwner : npub == activeAccountNpub
                                    ) {
                                        postAsPicked = npub
                                        configService.switchActiveAccount(to: npub)
                                    }
                                }
                            } else {
                                Text("No other accounts")
                            }
                        }
                        .task(id: AccountMenuAvatars.pictureURLs(npubs: configService.allAccountNpubs, profiles: nostrService.profiles)) {
                            accountAvatars.prefetch(AccountMenuAvatars.pictureURLs(npubs: configService.allAccountNpubs, profiles: nostrService.profiles))
                        }

                        ZStack(alignment: .topLeading) {
                            if content.isEmpty {
                                Text("What's happening?")
                                    .foregroundColor(.secondary.opacity(0.6))
                                    .padding(.top, 10)
                                    .padding(.leading, 4)
                            }

                            ComposeTextView(
                                text: $note.text,
                                selection: $note.selection,
                                isFocused: $isEditorFocused,
                                fontSize: ComposeView.editorFontSize,
                                minHeight: 200,
                                isLocked: isPosting,
                                onPasteMedia: isPosting ? nil : { handlePasteFromClipboard() },
                                onMediaFiles: isPosting ? nil : { files in Task { await attachDropped(files) } }
                            )
                                #if os(iOS)
                                .background(CaretFollower(trigger: "\(content.count)|\(mentionResults.isEmpty)|\(attachments.count)"))
                                #endif
                                .onChange(of: content) { oldValue, newValue in
                                    if note.appEdited {
                                        // A link written in is not typing.
                                        note.appEdited = false
                                    } else {
                                        updateMentionQuery(old: oldValue, new: newValue)
                                        updateEmojiQuery(old: oldValue, new: newValue)
                                    }
                                    scheduleAutoSave(newValue)
                                }
                        }
                    }

                    if !pinsAnsweredNote, let quoted = effectiveQuoteTo {
                        answeredCard(quoted, role: .quote)
                    }
                }
                .padding(20)
            }
            // A drag down the composer puts the keyboard away (iPad has no
            // other way out of it in a sheet).
            .scrollDismissesKeyboard(.interactively)
    }
}
