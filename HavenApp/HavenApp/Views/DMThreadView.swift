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
    /// The `@Name`s in the box, sent as nprofile (ChatMentionTokens).
    @State private var mentions = ChatMentionTokens()
    @State private var isSending: Bool = false
    /// What a long send is doing (compressing, then sending a video), shown above the message box.
    @State private var sendStage: String?
    @State private var sendError: String?
    @State private var scrollPosition: String?
    /// Whether the reader is at the bottom of the chat, and the newest message seen.
    @State private var followTracker = DMFollowTracker()
    @State private var useNIP04: Bool = false
    /// The NIP-04 banner's ✕, tapped once on this device: hidden in every chat (NIP04Banner).
    @AppStorage(NIP04Banner.storageKey) private var nip04BannerDismissed = false
    /// The message the next one answers (DMReply): long-press Reply or a swipe left.
    @State private var replyingTo: DMMessage?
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

    /// Someone you blocked: the inbox hides the chat, so it shows no history
    /// and takes no message; a send used to go out and the chat vanished (B3).
    private var isBlocked: Bool {
        DMRoom.isBlocked(counterpartyPubkey, in: configService.activeAccountBlockedHexPubkeys)
    }

    /// Several other people in this chat (DMRoom): its id lists them.
    private var isRoom: Bool { DMRoom.isRoom(counterpartyPubkey) }
    /// A group chat never uses NIP-04, whatever the switch says.
    private var legacy: Bool { useNIP04 && !isRoom }

    /// This chat's conversation, resolved as the chat opens and again each
    /// time the list publishes, not on every read: `messages` alone is read
    /// five times a body (MSG-3).
    @State private var conversation: DMConversation?

    init(counterpartyPubkey: String, initialMessage: String? = nil, showsClose: Bool = false) {
        self.counterpartyPubkey = counterpartyPubkey
        self.initialMessage = initialMessage
        self.showsClose = showsClose
        _conversation = State(initialValue: DMThreadView.resolve(DMService.shared.conversations, counterpartyPubkey))
    }

    private static func resolve(_ all: [DMConversation], _ id: String) -> DMConversation? {
        all.first(where: { $0.id == id })
    }

    private var messages: [DMMessage] {
        guard !isBlocked else { return [] }
        let all = conversation?.messages ?? []
        // In a group chat, a blocked member's own messages are hidden.
        guard isRoom else { return all }
        let blocked = configService.activeAccountBlockedHexPubkeys
        return all.filter { $0.isFromMe || !BlockedPeople.isBlocked($0.senderPubkey, in: blocked) }
    }

    /// Reply needs the parent's rumor id (not NIP-04, not a send still on its way).
    private func mayReply(to message: DMMessage) -> Bool {
        !legacy && !message.isNIP04 && message.rumorId != nil && message.sendState == nil
    }

    /// Who wrote a received message, for a reply's quote and bar.
    private func senderName(_ message: DMMessage) -> String {
        nostrService.profiles[message.senderPubkey]?.shownName ?? String(message.senderPubkey.prefix(8)) + "…"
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
                if NIP04Banner.shows(hasNIP04Messages: hasNIP04Messages, dismissed: nip04BannerDismissed) {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.shield")
                            .font(.appSystem(size: 11, weight: .semibold))
                        Text("Some messages use NIP-04 (legacy encryption). New messages default to NIP-17.")
                            .font(.appSystem(size: 11, weight: .medium))
                        Spacer()
                        Button {
                            withAnimation(Motion.toggle) { nip04BannerDismissed = true }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.appSystem(size: 10, weight: .semibold))
                                .frame(width: 24, height: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Dismiss")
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
                                        onRetry: { await dmService.resendFailed(message.id, in: counterpartyPubkey) },
                                        onRemove: { dmService.removeFailed(message.id, in: counterpartyPubkey) },
                                        mentionNames: MessageMentions.known(in: message.content, profiles: nostrService.profiles),
                                        onProfile: { showingProfile = IdentifiableString(id: $0) },
                                        reactions: dmService.reactionChips(on: message, in: counterpartyPubkey),
                                        me: dmService.loadedAccountPubkey,
                                        myReactions: dmService.myReactions(on: message, in: counterpartyPubkey),
                                        onReact: { pick in react(pick, to: message) },
                                        onUnreact: { reaction in unreact(reaction) },
                                        onReply: mayReply(to: message) ? { replyingTo = message } : nil,
                                        quote: DMReplyQuoteText.quote(for: message, in: messages, name: senderName),
                                        onQuote: DMReplyQuoteText.parent(of: message, in: messages).map { p in
                                            { withAnimation(Motion.scrollJump) { proxy.scrollTo(p.id, anchor: .center) } }
                                        },
                                        mediaWaits: !dmService.isInboxConversation(counterpartyPubkey)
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
                                                .onAppear { followTracker.hold.moved(markerY: y, height: geometry.size.height) }
                                                .onChange(of: y) { _, newY in
                                                    followTracker.hold.moved(markerY: newY, height: geometry.size.height)
                                                }
                                        }
                                    }
                                    .onDisappear { followTracker.hold.leftEnd(height: geometry.size.height) }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 16)
                        }
                        .coordinateSpace(name: Self.scrollSpace)
                        // Dragging the chat puts the keyboard away (B8).
                        .scrollDismissesKeyboard(.interactively)
                        // The newest message stays above the keyboard.
                        .modifier(DMEndHoldModifier(height: geometry.size.height, tracker: followTracker) {
                            proxy.scrollTo("bottom", anchor: .bottom)
                        })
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

                    // Protocol selector (compact inline)
                    HStack(spacing: 6) {
                        Image(systemName: legacy ? "lock.open" : "lock.fill")
                            .font(.appSystem(size: 10, weight: .medium))
                            .foregroundColor(legacy ? .orange.opacity(0.8) : .accentText.opacity(0.7))

                        Text(legacy ? "NIP-04 (legacy)" : "NIP-17 (encrypted)")
                            .font(.appSystem(size: 11, weight: .medium))
                            .foregroundColor(.secondary.opacity(0.8))

                        Spacer()

                        // A chat with several people only works over NIP-17.
                        if !isRoom {
                            Button(action: { withAnimation(Motion.toggle) { useNIP04.toggle() } }) {
                                Text("Switch")
                                    .font(.appSystem(size: 11, weight: .medium))
                                    .foregroundColor(.accentText)
                            }
                            .buttonStyle(.plain)
                        }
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

                    if let replyingTo, !legacy {
                        GroupReplyBar(name: replyingTo.isFromMe ? "yourself" : senderName(replyingTo),
                                      line: DMReply.preview(replyingTo.content)) { self.replyingTo = nil }
                            .padding(.horizontal, 20)
                            .padding(.bottom, 6)
                    }

                    if !tray.isEmpty || tray.isReading {
                        DMAttachmentRow(items: tray.items, isSending: isSending, isReading: tray.isReading) { tray.remove($0) }
                    }

                    // Message input: its own view, so typing re-renders only the
                    // row and not every bubble above (perf audit 2026-12-12 item 9).
                    DMComposerBar(text: $messageInput, mentions: $mentions,
                                  mayEverSend: !isBlocked && !isSending && !tray.isReading,
                                  isSending: isSending,
                                  trayItems: tray.items.count, failedItems: tray.failedCount,
                                  attachRoom: tray.room(nip04: legacy),
                                  members: DMRoom.members(counterpartyPubkey),
                                  me: dmService.loadedAccountPubkey,
                                  onPicked: { pickedPhotoItems = $0 },
                                  onVault: attachFromVault,
                                  onPaste: pasteClipboardImage,
                                  onSend: sendMessage,
                                  onTextChange: { text in
                                      DMDrafts.shared.set(text, account: draftAccount, counterparty: counterpartyPubkey)
                                  })
                    .padding(.horizontal, 14)
                    .padding(.bottom, 14)
                    .padding(.top, 4)
                }
                #if os(macOS)
                .background(Color(nsColor: .controlBackgroundColor))
                #else
                .background(Color.platformWindowBackground)
                #endif
                .disabled(isBlocked)
                .opacity(isBlocked ? 0.5 : 1)
            }
            .background(Color.platformWindowBackground.ignoresSafeArea())
            // A photo or video dragged in from Photos, Files or Safari goes out
            // with the next message, the same as one picked with the button.
            .onDrop(of: DroppedMedia.acceptedTypes, isTargeted: $isDropTargeted) { providers in
                // Every file dropped, up to the 10 a message holds.
                let fits = DMMultiAttach.accepted(providers, current: tray.items.count, nip04: legacy)
                guard !isSending, !fits.isEmpty else { return false }
                Task { await tray.reading { await attachDropped(fits) } }
                return true
            }
            .dropTargetHighlight(isDropTargeted, cornerRadius: 0)
            #if os(iOS)
            .modifier(PastesClipboardImage(action: pasteClipboardImage))
            #else
            .modifier(MacPastesClipboardMedia(onFiles: attachPastedFiles, onImage: pasteClipboardImage))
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
                Task { await tray.reading { await attachPhotos(items) } }
            }
            .mediaViewer(item: $showingMediaUrl, namespace: mediaZoom)
            .onChange(of: configService.activeAccountHexPubkey) { _, active in
                guard DMChatAccountGuard.mustClose(openedAs: openedAsAccount, active: active) else { return takeHeld() }
                // A send under way stops, and keeps what didn't go (finishSend).
                if isSending { presence.typedAtSwitch = messageInput } else { tray.discardAll() }
                messageInput = ""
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
                takeHeld()
                dmService.markRead(conversationWith: counterpartyPubkey)
                dmService.visibleConversation = counterpartyPubkey
                // The header's name for someone not loaded yet (B6).
                nostrService.fetchMissingProfiles(for: DMRoom.members(counterpartyPubkey))
            }
            .onReceive(ChatHeldMessages.shared.$revision.dropFirst().receive(on: DispatchQueue.main)) { _ in takeHeld() }
            .onReceive(dmService.$conversations) { all in
                conversation = DMThreadView.resolve(all, counterpartyPubkey)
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

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        // Heading to the bottom: a message landing mid-scroll still follows.
        followTracker.hold.headsToEnd()
        withAnimation {
            proxy.scrollTo("bottom", anchor: .bottom)
        }
    }

    @MainActor
    private func attachPhotos(_ items: [PhotosPickerItem]) async {
        for item in DMMultiAttach.accepted(items, current: legacy ? 0 : tray.items.count, nip04: legacy) {
            switch await DMAttachmentTray.media(from: item) {
            case .success(let media): tray.add(media, nip04: legacy)
            case .failure(let error): sendError = error.message
            }
        }
    }

    @MainActor
    private func attachDropped(_ providers: [NSItemProvider]) async {
        for provider in providers {
            switch await DMAttachmentTray.media(from: provider) {
            case .success(let media): tray.add(media, nip04: legacy)
            case .failure(let error): sendError = error.message
            }
        }
    }

    /// Vault items go on the tray as links: already hosted, nothing to upload.
    private func attachFromVault(_ items: [MediaItem]) {
        for item in items where !tray.add(DMPickedMedia(source: .hosted(ChatHostedMedia(item: item)), preview: nil),
                                          nip04: legacy) {
            sendError = "A message holds at most \(DMMultiAttach.maxItems) photos or videos."
            break
        }
    }

    #if os(macOS)
    private func attachPastedFiles(_ providers: [NSItemProvider]) {
        let fits = DMMultiAttach.accepted(providers, current: tray.items.count, nip04: legacy)
        guard !isSending, !fits.isEmpty else { return }
        Task { await tray.reading { await attachDropped(fits) } }
    }
    #endif

    private func pasteClipboardImage() {
        guard !isSending else { return }
        Task {
            await tray.reading {
                switch await DMAttachmentTray.pasted() {
                case .success(let media)?:
                    // Left the chat while it was read: its copy goes.
                    if !presence.isOnScreen { return media.discard() }
                    if !tray.add(media, nip04: legacy) { sendError = "A message holds at most \(DMMultiAttach.maxItems) photos or videos." }
                case .failure(let error)?: sendError = error.message
                case nil: sendError = DMAttachmentTray.nothingToPaste
                }
            }
        }
    }

    /// Long-press reactions (DMService+ReactionSending); a signer that
    /// declines says why in the usual alert.
    private func react(_ pick: ReactionPick, to message: DMMessage) {
        Task {
            do { try await dmService.sendReaction(pick, to: message, in: counterpartyPubkey) }
            catch { sendError = error.localizedDescription }
        }
    }

    private func unreact(_ reaction: MessageReaction) {
        Task {
            do { try await dmService.removeReaction(reaction.id, in: counterpartyPubkey) }
            catch { sendError = error.localizedDescription }
        }
    }

    private func sendMessage() {
        let trimmed = messageInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let items = tray.items
        guard !trimmed.isEmpty || !items.isEmpty, !isSending, !tray.isReading else { return }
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
        presence.typedAtSwitch = ""
        // Each @Name picked from the strip goes out as nostr:nprofile1… (a DM adds no p tag).
        let words = ChatFailedWords(typed: trimmed, mentions: mentions,
                                    resolved: mentions.resolve(trimmed, relay: nil).content)
        // NIP-04 has no replies: the bar is hidden there and nothing is tagged.
        let parent = legacy ? nil : replyingTo
        messageInput = ""
        replyingTo = nil
        tray.clearFailures()
        // The keyboard's late commit of a predicted word puts the sent text back.
        ChatComposerClear.afterSend(sent: trimmed, read: { messageInput }, clear: { messageInput = "" })

        let sender = DMMediaSender(dmService: dmService, configService: configService,
                                   nostrService: nostrService, to: counterpartyPubkey,
                                   lock: dmService.sendLock(as: openedAsAccount ?? ""))
        Task { @MainActor in
            if legacy {
                await sendLegacy(words, item: items.first, sender: sender)
            } else {
                await sendLocked(words, items: items, sender: sender, replyTo: parent)
            }
        }
    }

    /// NIP-17: the words first as their own kind 14, then each photo or video
    /// as its own kind 15, one after another in the order picked. One that
    /// fails stays on the tray in red and the rest still go; Retry sends the
    /// ones left. Words that fail stop the run before any photo goes.
    @MainActor
    private func sendLocked(_ words: ChatFailedWords, items: [DMPickedMedia], sender: DMMediaSender, replyTo parent: DMMessage?) async {
        var last: Int64?
        func stamp() -> Int64 {
            let next = DMMultiAttach.nextStamp(now: Int64(Date().timeIntervalSince1970), after: last)
            last = next
            return next
        }
        if !words.isBlank {
            do {
                try await dmService.sendDM(content: words.resolved, to: counterpartyPubkey, at: stamp(), replyTo: parent?.rumorId,
                                           lock: sender.lock)
            } catch {
                // The reply comes back with the words.
                if presence.isOnScreen, replyingTo == nil { replyingTo = parent }
                finishSend(words: words, failed: items.count, error: error, lock: sender.lock)
                return
            }
        }
        let run = await ChatSendRun.each(items, mayGo: { dmService.mayGo(sender.lock) }) { index, item in
            let count = DMMultiAttach.progress(index: index, of: items.count)
            sendStage = count
            // With no words, the first photo or video carries the reply.
            var itemSender = sender
            if words.isBlank, index == 0 { itemSender.replyTo = parent?.rumorId }
            try await itemSender.sendLocked(item, at: stamp()) { stage in
                let line = [count, stage].compactMap { $0 }.joined(separator: " ")
                sendStage = line.isEmpty ? nil : line
            }
            tray.sent(item.id)
            item.discard()
        }
        for (index, error) in run.failed {
            #if DEBUG
            print("Failed to send DM file: \(error)")
            #endif
            tray.markFailed(items[index].id, reason: error.localizedDescription)
        }
        finishSend(words: nil, failed: run.failed.count, error: nil, lock: sender.lock)
    }

    /// NIP-04 has no file message: the one photo or video is uploaded and its
    /// link goes in the text, as before.
    @MainActor
    private func sendLegacy(_ words: ChatFailedWords, item: DMPickedMedia?, sender: DMMediaSender) async {
        do {
            var link: URL?
            if let item { link = try await sender.legacyLink(item) }
            let content = DMAttachment.content(text: words.resolved, mediaURL: link)
            try await dmService.sendDM(content: content, to: counterpartyPubkey, useNIP04: true, lock: sender.lock)
            if let item {
                tray.sent(item.id)
                item.discard()
            }
            finishSend(words: nil, failed: 0, error: nil, lock: sender.lock)
        } catch {
            if let item { tray.markFailed(item.id, reason: error.localizedDescription) }
            finishSend(words: words, failed: item == nil ? 0 : 1, error: error, lock: sender.lock)
        }
    }

    /// Words that didn't go come back into the box, ahead of anything typed
    /// since (or wait for the chat to open again, if you left);
    /// photos that didn't go stay on the tray in red, with Retry.
    @MainActor
    private func finishSend(words: ChatFailedWords?, failed: Int, error: Error?, lock: ChatSendLock) {
        sendStage = nil
        let words = words.flatMap { $0.isBlank ? nil : $0 }
        if !dmService.mayGo(lock), words != nil || !tray.isEmpty {
            return keepForSender(words, account: lock.account)
        }
        guard presence.isOnScreen else {
            // Closed meanwhile: the words wait for the chat and a pill says so (B5).
            if words != nil || failed > 0 {
                DMSendFailedAway.report(words: words, hadMedia: failed > 0, account: draftAccount,
                                        counterparty: counterpartyPubkey,
                                        name: nostrService.profiles[counterpartyPubkey]?.bestName)
            }
            tray.discardAll()
            isSending = false
            return
        }
        isSending = false
        if let words {
            (messageInput, mentions) = words.back(into: messageInput, mentions: mentions)
            // A lone failed photo says why in its own red line; words get the alert.
            if let error { sendError = error.localizedDescription }
        }
        takeHeld()
    }

    /// The account changed while it was sending: nothing more goes out, and
    /// what didn't go waits for this chat to be open as the sender again.
    private func keepForSender(_ words: ChatFailedWords?, account: String) {
        let items = tray.takeAll(reason: ChatAccountChanged.message)
        let since = ChatFailedWords.joined(presence.typedAtSwitch, messageInput)
        presence.typedAtSwitch = ""
        messageInput = ""
        ChatHeldMessages.shared.hold(words: words, items: items, account: account, chat: counterpartyPubkey)
        ChatHeldMessages.shared.hold(words: ChatFailedWords(typed: since, mentions: mentions,
                                                            resolved: mentions.resolve(since, relay: nil).content),
                                     account: account, chat: counterpartyPubkey)
        isSending = false
        ErrorNotificationManager.shared.show(ChatAccountChanged.notice(words: words != nil, items: items.count))
        takeHeld()
    }

    /// Puts back what this chat, as this account, couldn't send while it was closed.
    private func takeHeld() {
        guard !isSending, presence.isOnScreen, let me = openedAsAccount, me == configService.activeAccountHexPubkey,
              let held = ChatHeldMessages.shared.take(account: me, chat: counterpartyPubkey) else { return }
        (messageInput, mentions) = held.back(into: messageInput, mentions: mentions)
        let left = legacy ? held.items : tray.putBack(held.items)
        ChatHeldMessages.shared.keepRest(left, account: me, chat: counterpartyPubkey)
    }
}

// MARK: - Preview

#Preview {
    DMThreadView(counterpartyPubkey: "recipient_pubkey")
        .environmentObject(NostrService.shared)
        .environmentObject(ConfigService.shared)
}
