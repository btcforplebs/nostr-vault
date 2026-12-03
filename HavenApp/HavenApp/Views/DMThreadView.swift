import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct DMThreadView: View {
    let counterpartyPubkey: String
    /// Typed into the message box on open, for the owner to edit or send —
    /// "Message seller" starts with the listing it is about.
    var initialMessage: String? = nil
    /// Presented as a sheet (profile, WoT, marketplace): a Close button on
    /// iOS too. The Mac always has one; pushed from the inbox, Back is enough.
    var showsClose: Bool = false

    @EnvironmentObject var nostrService: NostrService
    @EnvironmentObject var configService: ConfigService
    @StateObject private var dmService = DMService.shared

    @State private var messageInput: String = ""
    @State private var isSending: Bool = false
    /// What a long send is doing (compressing, then sending a video), shown above the message box.
    @State private var sendStage: String?
    @State private var sendError: String?
    @State private var scrollPosition: String?
    /// Whether the reader is at the bottom of the chat, and the newest message
    /// seen. A plain class in `@State`: the bottom marker writes it on every
    /// scroll frame, and that must not re-render the whole list.
    @State private var followTracker = FollowTracker()
    @State private var useNIP04: Bool = false
    /// The account this chat was opened as. A switch closes the chat and
    /// drops the draft, and Send refuses (A5, 2026-11-18).
    @State private var openedAsAccount: String?
    /// What the photo picker just handed over, moved onto the tray at once.
    @State private var pickedPhotoItems: [PhotosPickerItem] = []
    /// The photos and videos for the next message, up to 10 (DMMultiAttach).
    @State private var tray = DMAttachmentTray()
    /// A photo is being dragged over the conversation.
    @State private var isDropTargeted = false
    @State private var showingMediaUrl: IdentifiableURL?
    /// The other person's profile, opened from the header.
    @State private var showingProfile: IdentifiableString?
    @Namespace private var mediaZoom
    @Environment(\.dismiss) private var dismiss
    /// Still showing, for a send that fails after you left (B5).
    @State private var presence = DMThreadPresence()

    private var draftAccount: String { openedAsAccount ?? configService.activeAccountHexPubkey }

    private var canSend: Bool {
        !isBlocked && !isRoom && !isSending && (!tray.isEmpty || !messageInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    /// Someone you blocked: the inbox hides the chat, so it shows no history
    /// and takes no message; a send used to go out and the chat vanished (B3).
    private var isBlocked: Bool {
        DMRoom.isBlocked(counterpartyPubkey, in: configService.activeAccountBlockedHexPubkeys)
    }

    /// Several other people in this chat (DMRoom): its id lists them.
    private var isRoom: Bool { DMRoom.isRoom(counterpartyPubkey) }

    private var conversation: DMConversation? {
        dmService.conversations.first(where: { $0.id == counterpartyPubkey })
    }

    private var messages: [DMMessage] {
        guard !isBlocked else { return [] }
        let all = conversation?.messages ?? []
        // In a group chat, a blocked member's own messages are hidden.
        guard isRoom else { return all }
        let blocked = configService.activeAccountBlockedHexPubkeys
        return all.filter { $0.isFromMe || !BlockedPeople.isBlocked($0.senderPubkey, in: blocked) }
    }

    private var counterpartyProfile: FeedProfile? {
        nostrService.profiles[counterpartyPubkey]
    }

    private var hasNIP04Messages: Bool {
        conversation?.hasNIP04Messages ?? false
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // NIP-04 warning banner
                if hasNIP04Messages {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.shield")
                            .font(.appSystem(size: 11, weight: .semibold))
                        Text("Some messages use NIP-04 (legacy encryption). New messages default to NIP-17.")
                            .font(.appSystem(size: 11, weight: .medium))
                        Spacer()
                    }
                    .foregroundColor(.orange.opacity(0.9))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.orange.opacity(0.08))
                }

                // Messages ScrollView
                GeometryReader { geometry in
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 10) {
                                ForEach(messages) { message in
                                    MessageBubbleView(
                                        message: message,
                                        profile: isRoom ? nostrService.profiles[message.senderPubkey] : counterpartyProfile,
                                        senderName: isRoom && !message.isFromMe
                                            ? nostrService.profiles[message.senderPubkey]?.shownName ?? String(message.senderPubkey.prefix(8)) + "…"
                                            : nil,
                                        containerWidth: geometry.size.width,
                                        mediaZoom: mediaZoom,
                                        onOpenImage: { url, all in
                                            showingMediaUrl = IdentifiableURL(url: url, allURLs: all)
                                        },
                                        canRetry: dmService.canResend(message),
                                        onRetry: {
                                            Task { await dmService.resendFailed(message.id, in: counterpartyPubkey) }
                                        },
                                        onRemove: { dmService.removeFailed(message.id, in: counterpartyPubkey) }
                                    )
                                    .equatable()
                                    .id(message.id)
                                }

                                Spacer()
                                    .frame(height: 0)
                                    .id("bottom")
                                    // Where the end of the list sits on screen, so a
                                    // new message only pulls you down when you are
                                    // already at the bottom (A3, 2026-11-18).
                                    .background {
                                        GeometryReader { marker in
                                            let y = marker.frame(in: .named(Self.scrollSpace)).minY
                                            Color.clear
                                                .onAppear { followTracker.update(markerY: y, visibleHeight: geometry.size.height) }
                                                .onChange(of: y) { _, newY in
                                                    followTracker.update(markerY: newY, visibleHeight: geometry.size.height)
                                                }
                                        }
                                    }
                                    .onDisappear { followTracker.isNearBottom = false }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 16)
                        }
                        .coordinateSpace(name: Self.scrollSpace)
                        // Dragging the chat puts the keyboard away (B8).
                        .scrollDismissesKeyboard(.interactively)
                        .onAppear {
                            followTracker.newestID = messages.last?.id
                            scrollToBottom(proxy)
                        }
                        .onChange(of: messages.count) { _, _ in
                            let newest = messages.last
                            let follow = DMThreadFollow.shouldFollow(
                                wasNearBottom: followTracker.isNearBottom,
                                previousNewestID: followTracker.newestID,
                                newestID: newest?.id,
                                newestIsFromMe: newest?.isFromMe ?? false
                            )
                            followTracker.newestID = newest?.id
                            if follow { scrollToBottom(proxy) }
                        }
                    }
                }
                .overlay {
                    if isBlocked {
                        DMBlockedNotice()
                    } else if messages.isEmpty && dmService.isLoading {
                        // History still loading: not "Start a conversation" yet (B7).
                        ProgressView()
                    } else if messages.isEmpty {
                        Text("Start a conversation")
                            .font(.appSystem(size: 15))
                            .foregroundColor(.secondary)
                    }
                }

                // Input Area
                VStack(spacing: 0) {
                    Divider()
                        .opacity(0.5)

                    if isRoom { DMRoomReplyNotice() }

                    // Protocol selector (compact inline)
                    HStack(spacing: 6) {
                        Image(systemName: useNIP04 ? "lock.open" : "lock.fill")
                            .font(.appSystem(size: 10, weight: .medium))
                            .foregroundColor(useNIP04 ? .orange.opacity(0.8) : .accentText.opacity(0.7))

                        Text(useNIP04 ? "NIP-04 (legacy)" : "NIP-17 (encrypted)")
                            .font(.appSystem(size: 11, weight: .medium))
                            .foregroundColor(.secondary.opacity(0.8))

                        Spacer()

                        Button(action: { withAnimation(Motion.toggle) { useNIP04.toggle() } }) {
                            Text("Switch")
                                .font(.appSystem(size: 11, weight: .medium))
                                .foregroundColor(.accentText)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 10)
                    .padding(.bottom, 6)

                    if let sendStage {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(sendStage).font(.appSystem(size: 13)).foregroundColor(.secondary)
                            Spacer()
                        }
                        .padding(.horizontal, 20)
                        .padding(.bottom, 6)
                        .accessibilityElement(children: .combine)
                    }

                    if !tray.isEmpty {
                        DMAttachmentRow(items: tray.items, isSending: isSending) { tray.remove($0) }
                    }

                    // Message input
                    HStack(alignment: .bottom, spacing: 10) {
                        // Photos and videos from one button (Logen 2026-11-06).
                        // Up to 10 at once, sent in the order picked (DMMultiAttach); NIP-04 takes one.
                        PhotosPicker(selection: $pickedPhotoItems, maxSelectionCount: max(1, tray.room(nip04: useNIP04)),
                                     selectionBehavior: .ordered, matching: .any(of: [.images, .videos])) {
                            Image(systemName: "photo")
                                .font(.appSystem(size: 17, weight: .medium))
                                .foregroundColor(.accentText)
                                .frame(width: 34, height: 34)
                        }
                        .buttonStyle(.plain)
                        .disabled(isSending || tray.room(nip04: useNIP04) == 0)
                        .accessibilityLabel("Attach photos or videos")
                        #if os(iOS)
                        // A photo copied in another app, without a keyboard for ⌘V:
                        // press and hold (or right-click) the photo button.
                        .contextMenu {
                            Button {
                                pasteClipboardImage()
                            } label: {
                                Label("Paste Photo", systemImage: "doc.on.clipboard")
                            }
                            .disabled(isSending)
                        }
                        #endif

                        TextField("Message...", text: $messageInput, axis: .vertical)
                            .textFieldStyle(.plain)
                            .lineLimit(1...5)
                            .font(.appSystem(size: 15))
                            #if os(macOS)
                            // Return sends, the way every desktop chat client does.
                            // Nothing is lost by taking the key: a vertical-axis
                            // TextField on macOS ignores plain Return anyway — Option
                            // + Return is what inserts a newline, and still does.
                            .onSubmit { sendMessage() }
                            #endif
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(Color.platformSecondaryGroupedBackground)
                            .clipShape(RoundedRectangle(cornerRadius: 22))
                            .overlay(
                                RoundedRectangle(cornerRadius: 22)
                                    .stroke(Color.borderStrong, lineWidth: 1)
                            )

                        Button(action: sendMessage) {
                            if isSending {
                                ProgressView()
                                    .frame(width: 34, height: 34)
                            } else {
                                DMSendButtonLabel(label: DMMultiAttach.label(items: tray.items.count, failed: tray.failedCount),
                                                  enabled: canSend)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(!canSend)
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 14)
                    .padding(.top, 4)
                }
                #if os(macOS)
                .background(Color(nsColor: .controlBackgroundColor))
                #else
                .background(Color.platformWindowBackground)
                #endif
                .disabled(isBlocked || isRoom)
                .opacity(isBlocked || isRoom ? 0.5 : 1)
            }
            .background(Color.platformWindowBackground.ignoresSafeArea())
            // A photo or video dragged in from Photos, Files or Safari goes out
            // with the next message, the same as one picked with the button.
            .onDrop(of: DroppedMedia.acceptedTypes, isTargeted: $isDropTargeted) { providers in
                // Every file dropped, up to the 10 a message holds.
                let fits = DMMultiAttach.accepted(providers, current: tray.items.count, nip04: useNIP04)
                guard !isSending, !fits.isEmpty else { return false }
                Task { await attachDropped(fits) }
                return true
            }
            .dropTargetHighlight(isDropTargeted, cornerRadius: 0)
            #if os(iOS)
            .modifier(PastesClipboardImage(action: pasteClipboardImage))
            #endif
            .navigationTitle(isRoom ? DMRoomAvatar.title(DMRoom.members(counterpartyPubkey), profiles: nostrService.profiles)
                                    : counterpartyProfile?.bestName ?? "DM")
            .toolbar {
                // Who this is, and a way to their profile (Android DMThreadScreen).
                ToolbarItem(placement: .principal) {
                    if isRoom {
                        DMRoomHeader(members: DMRoom.members(counterpartyPubkey), profiles: nostrService.profiles) {
                            showingProfile = IdentifiableString(id: $0)
                        }
                    } else {
                    Button { showingProfile = IdentifiableString(id: counterpartyPubkey) } label: {
                        HStack(spacing: 8) {
                            AvatarView(url: counterpartyProfile?.pictureURL, pubkey: counterpartyPubkey, size: 28)
                            Text(counterpartyProfile?.shownName ?? String(counterpartyPubkey.prefix(8)) + "…")
                                .font(.appSystem(size: 15, weight: .semibold))
                                .foregroundColor(.primary)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens their profile")
                    }
                }
                // Voice and video calls (NIP-AC, Views/Calls), one to one only.
                ToolbarItem(placement: .primaryAction) {
                    if !isRoom { DMCallButtons(peer: counterpartyPubkey, isBlocked: isBlocked) }
                }
            }
            .sheet(item: $showingProfile) { p in
                ProfileView(pubkey: p.id, onDismiss: { showingProfile = nil })
                    .environmentObject(nostrService)
                    .environmentObject(configService)
            }
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if showsClose {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(String(localized: "dm.inbox.close")) { dismiss() }
                    }
                }
            }
            #else
            // Presented as a sheet from the profile, where there is no title bar and no
            // swipe-down: Escape or this button is the only way back out. Pushed from the
            // inbox, the same dismiss pops the thread.
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "dm.inbox.close")) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
            #endif
            .alert("Failed to Send", isPresented: Binding<Bool>(
                get: { sendError != nil },
                set: { if !$0 { sendError = nil } }
            )) {
                Button("OK") { sendError = nil }
            } message: {
                if let sendError = sendError {
                    Text(sendError)
                }
            }
            .onChange(of: pickedPhotoItems) { _, items in
                guard !items.isEmpty else { return }
                pickedPhotoItems = []
                Task { await attachPhotos(items) }
            }
            .mediaViewer(item: $showingMediaUrl, namespace: mediaZoom)
            .onChange(of: configService.activeAccountHexPubkey) { _, active in
                guard DMChatAccountGuard.mustClose(openedAs: openedAsAccount, active: active) else { return }
                messageInput = ""
                tray.discardAll()
                dismiss()
            }
            .onAppear {
                if openedAsAccount == nil { openedAsAccount = configService.activeAccountHexPubkey }
                presence.isOnScreen = true
                // What you were typing here last time comes back (B9); a
                // "Message seller" opening text only when there is none.
                if messageInput.isEmpty {
                    messageInput = DMDrafts.shared.text(account: draftAccount, counterparty: counterpartyPubkey)
                        ?? initialMessage ?? ""
                }
                dmService.markRead(conversationWith: counterpartyPubkey)
                dmService.visibleConversation = counterpartyPubkey
                // The header's name for someone not loaded yet (B6).
                nostrService.fetchMissingProfiles(for: DMRoom.members(counterpartyPubkey))
            }
            .onChange(of: messageInput) { _, text in
                DMDrafts.shared.set(text, account: draftAccount, counterparty: counterpartyPubkey)
            }
            .onDisappear {
                presence.isOnScreen = false
                // The words stay as a draft; a picked video's temp file goes (B9).
                if !isSending { tray.discardAll() }
                if dmService.visibleConversation == counterpartyPubkey {
                    dmService.visibleConversation = nil
                }
            }
            // A message that came while the app was away counts until you are
            // back on this thread (DMUnreadRule); back, it is read here.
            .onReceive(NotificationCenter.default.publisher(for: Self.becameActive)) { _ in
                if dmService.visibleConversation == counterpartyPubkey, (conversation?.unreadCount ?? 0) > 0 {
                    dmService.markRead(conversationWith: counterpartyPubkey)
                }
            }
        }
    }

    #if os(iOS)
    private static let becameActive = UIApplication.didBecomeActiveNotification
    #else
    private static let becameActive = NSApplication.didBecomeActiveNotification
    #endif

    private static let scrollSpace = "dmThreadScroll"

    private final class FollowTracker {
        /// Starts true: a chat opens at the bottom.
        var isNearBottom = true
        var newestID: String?

        func update(markerY: CGFloat, visibleHeight: CGFloat) {
            isNearBottom = DMThreadFollow.isNearBottom(bottomMarkerY: markerY, visibleHeight: visibleHeight)
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        // Heading to the bottom: a message landing mid-scroll still follows.
        followTracker.isNearBottom = true
        withAnimation {
            proxy.scrollTo("bottom", anchor: .bottom)
        }
    }

    @MainActor
    private func attachPhotos(_ items: [PhotosPickerItem]) async {
        for item in DMMultiAttach.accepted(items, current: useNIP04 ? 0 : tray.items.count, nip04: useNIP04) {
            switch await DMAttachmentTray.media(from: item) {
            case .success(let media): tray.add(media, nip04: useNIP04)
            case .failure(let error): sendError = error.message
            }
        }
    }

    @MainActor
    private func attachDropped(_ providers: [NSItemProvider]) async {
        for provider in providers {
            switch await DMAttachmentTray.media(from: provider) {
            case .success(let media): tray.add(media, nip04: useNIP04)
            case .failure(let error): sendError = error.message
            }
        }
    }

    private func pasteClipboardImage() {
        guard !isSending else { return }
        guard let data = PlatformClipboard.getImageData() else {
            sendError = "There's no photo on the clipboard."
            return
        }
        switch DMAttachmentTray.photo(data) {
        case .success(let media):
            if !tray.add(media, nip04: useNIP04) { sendError = "A message holds at most \(DMMultiAttach.maxItems) photos or videos." }
        case .failure(let error): sendError = error.message
        }
    }

    private func sendMessage() {
        let trimmed = messageInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let items = tray.items
        guard !trimmed.isEmpty || !items.isEmpty, !isSending else { return }
        guard DMChatAccountGuard.maySend(openedAs: openedAsAccount,
                                         active: configService.activeAccountHexPubkey) else {
            sendError = "You switched account. Open the chat again to send from this one."
            return
        }
        // Before anything is cleared or uploaded: the words stay to be fixed.
        if SecretKeyLeak.containsSecretKey(trimmed) {
            sendError = SecretKeyLeak.blockMessage
            return
        }

        isSending = true
        let messageToSend = trimmed
        messageInput = ""
        tray.clearFailures()
        #if os(iOS)
        // Tapping send while the keyboard holds an uncommitted word (an inline
        // prediction or autocorrect suggestion) makes UIKit commit it after the
        // clear above, which writes the sent text back into the field. Clear
        // again once that commit has landed, unless it's new typing.
        DispatchQueue.main.async {
            let leftover = messageInput.trimmingCharacters(in: .whitespacesAndNewlines)
            if !leftover.isEmpty && messageToSend.contains(leftover) {
                messageInput = ""
            }
        }
        #endif

        let sender = DMMediaSender(dmService: dmService, configService: configService,
                                   nostrService: nostrService, to: counterpartyPubkey)
        Task { @MainActor in
            if useNIP04 {
                await sendLegacy(messageToSend, item: items.first, sender: sender)
            } else {
                await sendLocked(messageToSend, items: items, sender: sender)
            }
        }
    }

    /// NIP-17: the words first as their own kind 14, then each photo or video
    /// as its own kind 15, one after another in the order picked. One that
    /// fails stays on the tray in red and the rest still go; Retry sends the
    /// ones left. Words that fail stop the run before any photo goes.
    @MainActor
    private func sendLocked(_ words: String, items: [DMPickedMedia], sender: DMMediaSender) async {
        var last: Int64?
        func stamp() -> Int64 {
            let next = DMMultiAttach.nextStamp(now: Int64(Date().timeIntervalSince1970), after: last)
            last = next
            return next
        }
        if !words.isEmpty {
            do {
                try await dmService.sendDM(content: words, to: counterpartyPubkey, at: stamp())
            } catch {
                finishSend(words: words, failed: items.count, error: error)
                return
            }
        }
        var failed = 0
        for (index, item) in items.enumerated() {
            let count = DMMultiAttach.progress(index: index, of: items.count)
            sendStage = count
            do {
                try await sender.sendLocked(item, at: stamp()) { stage in
                    let line = [count, stage].compactMap { $0 }.joined(separator: " ")
                    sendStage = line.isEmpty ? nil : line
                }
                tray.sent(item.id)
                item.discard()
            } catch {
                #if DEBUG
                print("Failed to send DM file: \(error)")
                #endif
                failed += 1
                tray.markFailed(item.id, reason: error.localizedDescription)
            }
        }
        finishSend(words: "", failed: failed, error: nil)
    }

    /// NIP-04 has no file message: the one photo or video is uploaded and its
    /// link goes in the text, as before.
    @MainActor
    private func sendLegacy(_ words: String, item: DMPickedMedia?, sender: DMMediaSender) async {
        do {
            var link: URL?
            if let item { link = try await sender.legacyLink(item) }
            let content = DMAttachment.content(text: words, mediaURL: link)
            try await dmService.sendDM(content: content, to: counterpartyPubkey, useNIP04: true)
            if let item {
                tray.sent(item.id)
                item.discard()
            }
            finishSend(words: "", failed: 0, error: nil)
        } catch {
            if let item { tray.markFailed(item.id, reason: error.localizedDescription) }
            finishSend(words: words, failed: item == nil ? 0 : 1, error: error)
        }
    }

    /// Words that didn't go come back into the box (or the draft, if you left);
    /// photos that didn't go stay on the tray in red, with Retry.
    @MainActor
    private func finishSend(words: String, failed: Int, error: Error?) {
        sendStage = nil
        guard presence.isOnScreen else {
            // Closed meanwhile: the words wait as the chat's draft and a pill says so (B5).
            if !words.isEmpty || failed > 0 {
                DMSendFailedAway.report(words: words, hadMedia: failed > 0, account: draftAccount,
                                        counterparty: counterpartyPubkey,
                                        name: nostrService.profiles[counterpartyPubkey]?.bestName)
            }
            tray.discardAll()
            isSending = false
            return
        }
        isSending = false
        if !words.isEmpty { messageInput = words }
        // A lone failed photo says why in its own red line; words get the alert.
        if let error, !words.isEmpty { sendError = error.localizedDescription }
    }
}

// MARK: - Message Bubble

struct MessageBubbleView: View {
    let message: DMMessage
    let profile: FeedProfile?
    /// Who wrote it, above a received bubble in a group chat (DMRoom).
    var senderName: String? = nil
    var containerWidth: CGFloat = 360
    var mediaZoom: Namespace.ID? = nil
    /// Opens a photo the message carries; the second argument is all of them.
    var onOpenImage: ((URL, [URL]) -> Void)? = nil
    /// Not sent: whether Try again is offered, and what Try again / Remove do (DMSendStatusLine).
    var canRetry: Bool = false
    var onRetry: (() -> Void)? = nil
    var onRemove: (() -> Void)? = nil
    /// Settings the bubble draws with (clean mode is read again in the body),
    /// taken when it is made so `==`
    /// (MessageBubbleView+Equatable) sees a change to them.
    var masked = CleanMode.isOn
    var outlined = ConfigService.shared.config.useOLED

    /// The text with its links marked; on a sent (purple) bubble they are
    /// underlined white rather than tinted, so they still read as links.
    static func linked(_ text: String, fromMe: Bool) -> AttributedString {
        var out = ProfileBioLinks.attributed(text)
        guard fromMe else { return out }
        for run in out.runs where run.link != nil {
            out[run.range].underlineStyle = .single
        }
        return out
    }

    /// The message's photos and videos, and its text without their links.
    private var parts: (text: String, images: [URL], videos: [URL]) { DMAttachment.split(message.content, withVideos: true) }

    private var sentCorners: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: 18, bottomLeadingRadius: 18, bottomTrailingRadius: 6, topTrailingRadius: 18
        )
    }

    private var receivedCorners: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: 18, bottomLeadingRadius: 6, bottomTrailingRadius: 18, topTrailingRadius: 18
        )
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 0) {
            if message.isFromMe {
                Spacer(minLength: 60)
            } else {
                if let profile = profile {
                    AvatarView(url: profile.pictureURL, pubkey: message.senderPubkey, size: 28)
                        .clipShape(Circle())
                        .padding(.trailing, 8)
                } else {
                    Circle()
                        .fill(Color.secondary.opacity(0.2))
                        .frame(width: 28, height: 28)
                        .padding(.trailing, 8)
                }
            }

            VStack(alignment: message.isFromMe ? .trailing : .leading, spacing: 3) {
                if let senderName {
                    Text(senderName)
                        .font(.appSystem(size: 11, weight: .semibold))
                        .foregroundColor(.secondary)
                        .padding(.leading, 6)
                        .lineLimit(1)
                }
                VStack(alignment: .leading, spacing: 0) {
                    let split = parts
                    // Locked photos and videos (DMFile) open from their decrypted copy; the swipe list holds only plain links.
                    let openable = (split.images + split.videos).filter { DMFile.parseLink($0.absoluteString) == nil }
                    ForEach(split.images, id: \.absoluteString) { url in
                        if let sealed = DMFile.parseLink(url.absoluteString) {
                            LockedDMPhotoTile(sealed: sealed, size: min(240, containerWidth * 0.6), mediaZoom: mediaZoom) { local in
                                onOpenImage?(local, [local])
                            }
                        } else {
                        Button {
                            onOpenImage?(url, openable)
                        } label: {
                            RetryableAsyncImage(url: url, contentMode: .fill, targetSize: CGSize(width: 600, height: 600))
                                .frame(width: min(240, containerWidth * 0.6), height: min(240, containerWidth * 0.6))
                                .clipped()
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .mediaZoomSource(url, namespace: mediaZoom)
                        .accessibilityLabel("Photo")
                        }
                    }
                    ForEach(split.videos, id: \.absoluteString) { url in
                        if let sealed = DMFile.parseLink(url.absoluteString) {
                            LockedDMVideoTile(sealed: sealed, size: min(240, containerWidth * 0.6), mediaZoom: mediaZoom) { local in
                                onOpenImage?(local, [local])
                            }
                        } else {
                        Button {
                            onOpenImage?(url, openable)
                        } label: {
                            DMVideoTile(url: url, size: min(240, containerWidth * 0.6))
                        }
                        .buttonStyle(.plain)
                        .mediaZoomSource(url, namespace: mediaZoom)
                        }
                    }

                    if !split.text.isEmpty || (split.images.isEmpty && split.videos.isEmpty) {
                        // Links found as in a bio (no markdown read), and a tap
                        // opens the in-app browser by the post-link rules.
                        Text(CleanMode.shown(Self.linked(split.text, fromMe: message.isFromMe)))
                            .font(.appSystem(size: 15))
                            .foregroundColor(message.isFromMe ? .onAccent : .primary)
                            .tint(message.isFromMe ? Color.onAccent : .havenPurple)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .textSelection(.enabled)
                            .environment(\.openURL, OpenURLAction { InAppBrowser.route($0) })
                    }

                    if message.isNIP04 {
                        HStack(spacing: 3) {
                            Image(systemName: "lock.open")
                                .font(.appSystem(size: 8, weight: .medium))
                            Text("NIP-04")
                                .font(.appSystem(size: 9, weight: .medium))
                        }
                        .foregroundColor(message.isFromMe ? .onAccent.opacity(0.6) : .orange.opacity(0.8))
                        .padding(.horizontal, 14)
                        .padding(.top, split.text.isEmpty ? 8 : 0)
                        .padding(.bottom, 8)
                    }
                }
                .background(
                    Group {
                        if message.isFromMe {
                            LinearGradient(
                                colors: [.havenPurple, .havenPurpleDark],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        } else {
                            Color.platformSecondaryGroupedBackground
                        }
                    }
                )
                .clipShape(message.isFromMe ? AnyShape(sentCorners) : AnyShape(receivedCorners))
                // Not out yet (or not at all): the bubble reads as not sent.
                .opacity(message.sendState == nil ? 1 : 0.6)
                .overlay(
                    Group {
                        if !message.isFromMe && outlined {
                            receivedCorners
                                .stroke(Color.platformSeparator, lineWidth: 0.8)
                        }
                    }
                )

                DMSendStatusLine(message: message, canRetry: canRetry, onRetry: onRetry, onRemove: onRemove)
            }
            .frame(maxWidth: containerWidth * 0.75, alignment: message.isFromMe ? .trailing : .leading)

            if !message.isFromMe {
                Spacer(minLength: 60)
            }
        }
        .frame(maxWidth: .infinity, alignment: message.isFromMe ? .trailing : .leading)
    }
}

// MARK: - Preview

#Preview {
    DMThreadView(counterpartyPubkey: "recipient_pubkey")
        .environmentObject(NostrService.shared)
        .environmentObject(ConfigService.shared)
}
