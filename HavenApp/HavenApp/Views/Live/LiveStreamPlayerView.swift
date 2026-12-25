import SwiftUI
import AVFoundation

/// Player for one live stream: the video, the chat everyone else in the stream
/// is reading, and a zap button — plus the report and block affordances Apple's
/// UGC rules require on any surface showing third-party video.
struct LiveStreamPlayerView: View {
    let stream: LiveStream
    var onBlocked: ((String) -> Void)? = nil

    @EnvironmentObject var nostrService: NostrService
    @EnvironmentObject var configService: ConfigService
    @Environment(\.dismiss) var dismiss
    @StateObject var chat = LiveChatService()
    /// Emoji reactions floating over the video (plan §5b), never in the chat.
    @StateObject private var reactions = ReactionBurstModel()
    @State private var showsReactionBar = false

    @State private var showingReportDialog = false
    @State private var showingBlockConfirm = false
    @State var reportingMessage: LiveChatMessage?
    @State private var draft = ""
    /// Why the last chat message didn't go out.
    @State private var sendFailure: String?
    @State private var zapSheet: ZapSheetContext?
    @State private var zapFailure: String?
    /// The bolt shows only when this account can zap (a wallet, the zap switch on, a signer).
    @ObservedObject private var walletState = WalletState.shared
    @State private var noLightningAddress = false
    @FocusState var composerFocused: Bool
    @State var sheet: LivePlayerSheet?
    @State var mutingMessage: LiveChatMessage?
    @State private var attachFailure: String?
    /// The video fills the screen, sideways on a phone; see `LiveFullScreen`.
    @State var isFullScreen = false
    /// In full screen, the chat laid over the right of the video.
    @State var showsChatOverlay = false
    /// The mini player's player, when this is the stream it has minimized —
    /// read once, as the window opens. The window shows that player's video
    /// instead of opening the stream again: a second player meant the sound
    /// stopped, reconnected and skipped on every pop-out and swipe away
    /// (Logen, 2026-10-05).
    @State var miniPlayer: AVPlayer?

    init(stream: LiveStream, onBlocked: ((String) -> Void)? = nil) {
        self.stream = stream
        self.onBlocked = onBlocked
        let mini = MusicPlayerService.shared
        _miniPlayer = State(initialValue: mini.liveStream?.address == stream.address ? mini.livePlayer : nil)
    }

    var profile: FeedProfile? { nostrService.profiles[stream.hostPubkey] }
    var hostName: String {
        profile?.bestName ?? "npub…" + String(stream.hostPubkey.suffix(6))
    }

    var body: some View {
        VStack(spacing: 0) {
            if let url = stream.streamingURL {
                // The player with picture-in-picture: starting PiP closes this
                // sheet, and the stream keeps playing in its floating window
                // while you browse the rest of the app.
                FullScreenVideoPlayer(url: url, onPiPStart: { dismiss() },
                                      sharedPlayer: miniPlayer,
                                      onSharedResume: { MusicPlayerService.shared.resume() },
                                      liveTitle: stream.title, posterURL: artURL)
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .overlay(alignment: .topLeading) { if !isFullScreen { videoControlsLeading } }
                    .overlay(alignment: .topTrailing) { if !isFullScreen { videoControlsTrailing } }
                    .overlay(alignment: .bottomTrailing) {
                        ReactionOverlay(model: reactions, faceOk: reactionFaceOk)
                    }
                    // A 16:9 video sized to the width of a phone in landscape
                    // is taller than the screen, and a VStack that cannot fit
                    // its children pushes the last one — the composer — off the
                    // bottom. Cap the video instead; the chat takes the rest.
                    // Full screen lifts the cap: the video is all there is.
                    .frame(maxWidth: .infinity, maxHeight: isFullScreen ? .infinity : 320)
                    .background(Color.black)
                    // Only the picture runs under the notch and the corners;
                    // the controls and the chat over it keep to the safe area.
                    .ignoresSafeArea(.container, edges: isFullScreen ? .all : [])
            }

            // Kept after the video in the same stack, so entering full screen
            // leaves the player where it is instead of building a new one.
            if !isFullScreen {
                header
                Divider()
                chatColumn
            }
        }
        // The composer is an inset rather than the last row of the stack, so it
        // is laid out against the safe area and rides above the keyboard
        // instead of being something the rest of the screen can push away.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !isFullScreen {
                VStack(spacing: 0) {
                    Divider()
                    if showsReactionBar {
                        ReactionBar(onPick: sendReaction(_:))
                            .padding(.top, 8)
                    }
                    composer
                }
                .background(.regularMaterial)
            }
        }
        .overlay(alignment: .trailing) {
            if isFullScreen && showsChatOverlay { chatOverlay }
        }
        .overlay(alignment: .topLeading) { if isFullScreen { videoControlsLeading } }
        .overlay(alignment: .topTrailing) { if isFullScreen { videoControlsTrailing } }
        .background(isFullScreen ? Color.black : Color.platformWindowBackground)
        #if os(iOS)
        .statusBarHidden(isFullScreen)
        .persistentSystemOverlays(isFullScreen ? .hidden : .automatic)
        #endif
        .onAppear {
            nostrService.fetchMissingProfiles(for: [stream.hostPubkey])
            chat.connect(to: stream)
        }
        .onReceive(chat.reactions) { reactions.add($0) }
        #if os(iOS)
        // Nobody sees the chat in the background (perf review #5).
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            chat.pauseInBackground(stream)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            chat.resumeInForeground()
        }
        #endif
        .onDisappear {
            chat.disconnect()
            if isFullScreen { LiveFullScreen.exit() }
            // A shared player is the mini player's, which carries on, back
            // to sound only unless PiP shows it now.
            if miniPlayer == nil { releaseVideo() } else { MusicPlayerService.shared.liveVideoShown(false) }
        }
        .sheet(isPresented: $showingReportDialog) {
            // Reporting also blocks, which is what the existing dialog does
            // everywhere else in the app — so the stream must leave the grid.
            UGCReportingDialog(eventId: nil, pubkey: stream.hostPubkey, onDismiss: { showingReportDialog = false }) {
                showingReportDialog = false
                onBlocked?(stream.hostPubkey)
                dismiss()
            }
            .environmentObject(nostrService)
            .environmentObject(configService)
        }
        .sheet(item: $reportingMessage) { message in
            // A zap row is attributed to the payer, so report the id of the
            // event that actually carries the text — the receipt, for a zap.
            // The menu only offers Report on a row with a proven author.
            UGCReportingDialog(eventId: message.id, pubkey: message.authorPubkey ?? "",
                               onDismiss: { reportingMessage = nil }) {
                reportingMessage = nil
            }
            .environmentObject(nostrService)
            .environmentObject(configService)
        }
        .sheet(item: $sheet) { item in
            sheetContent(item)
        }
        .sheet(item: $zapSheet) { context in
            CustomZapSheet(defaultAmount: context.defaultAmount) { amount, comment in
                sendZap(amountSats: amount, sheetComment: comment)
            }
            #if os(iOS)
            .presentationDetents([.height(440), .medium])
            .smallSheetSizing()
            .presentationDragIndicator(.visible)
            .presentationBackground(Color.platformWindowBackground)
            #endif
        }
        // The video has its own sound; don't play the mini player over it.
        // Sharing the mini player's, the sound is the video's and plays on.
        .onAppear {
            let mini = MusicPlayerService.shared
            // Nor a clip left playing in the feed behind this window.
            VideoPlayerCache.shared.pauseOthers(than: miniPlayer ?? stream.streamingURL.flatMap(VideoPlayerCache.shared.storedPlayer))
            if miniPlayer == nil { mini.pause() } else {
                // Same player, same item: only its quality goes back up.
                mini.liveVideoShown(true)
                if !mini.isPlaying { mini.resume() }
            }
        }
        .alert("Block this host?", isPresented: $showingBlockConfirm) {
            Button("Block", role: .destructive) {
                blockHost()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Their streams and posts stop appearing for you.")
        }
        .alert(muteTitle, isPresented: Binding(get: { mutingMessage != nil }, set: { if !$0 { mutingMessage = nil } })) {
            Button("Mute", role: .destructive) {
                if let author = mutingMessage?.authorPubkey { mute(author) }
                mutingMessage = nil
            }
            Button("Cancel", role: .cancel) { mutingMessage = nil }
        } message: {
            Text("Their messages and posts stop appearing for you. Undo it in Settings, Blocked.")
        }
        .alert("Couldn't add that", isPresented: Binding(get: { attachFailure != nil }, set: { if !$0 { attachFailure = nil } })) {
            Button("OK", role: .cancel) { attachFailure = nil }
        } message: {
            Text(attachFailure ?? "")
        }
        .alert("Message not sent", isPresented: Binding(get: { sendFailure != nil }, set: { if !$0 { sendFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(sendFailure ?? "")
        }
        .alert("No Lightning address", isPresented: $noLightningAddress) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("\(hostName) has not published one, so there is nowhere to send sats.")
        }
        .alert("Zap failed", isPresented: Binding(get: { zapFailure != nil }, set: { if !$0 { zapFailure = nil } })) {
            Button("OK", role: .cancel) { zapFailure = nil }
        } message: {
            Text(zapFailure ?? "")
        }
        .environment(\.liveAvatarOpensStream, false)
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(stream.title ?? "Untitled stream")
                .font(.appSystem(size: 16, weight: .bold))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button { sheet = .profile(stream.hostPubkey) } label: {
                    HStack(spacing: 8) {
                        AvatarView(url: profile?.pictureURL, pubkey: stream.hostPubkey, size: 24)
                        Text(hostName)
                            .font(.appSystem(size: 12, weight: .semibold))
                            .foregroundColor(.primary)
                            .lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens their profile")
                if let participants = stream.participants {
                    Text("· \(participants) watching")
                        .font(.appSystem(size: 11))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                LiveHostFollowButton(pubkey: stream.hostPubkey, name: hostName)
                LiveStreamMoreMenu(
                    stream: stream, hostName: hostName,
                    onShareAsNote: { sheet = .shareNote(shareNoteText) },
                    onShareProfile: { sheet = .shareProfile(stream.hostPubkey) },
                    onReport: { showingReportDialog = true },
                    onBlock: { showingBlockConfirm = true })
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - Chat

    var chatColumn: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if chat.messages.isEmpty {
                        Text("No messages yet. Say hello.")
                            .font(.appSystem(size: 13))
                            .foregroundColor(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.top, 30)
                    }
                    ForEach(chat.messages) { message in
                        LiveChatRowView(message: message,
                                        profile: message.authorPubkey.flatMap { nostrService.profiles[$0] },
                                        onOpenProfile: { sheet = .profile($0) },
                                        // Full screen keeps the phone sideways;
                                        // the media viewer turns it back upright.
                                        onOpenMedia: isFullScreen ? nil : { sheet = .media($0) })
                            .id(message.id)
                            .contextMenu { chatRowMenu(message) }
                    }
                    // Anchor: scrolling to the last message leaves its bottom
                    // edge flush with the composer, which reads as truncated.
                    Color.clear.frame(height: 1).id(Self.chatBottomAnchor)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            // Drag the chat down, or tap it, to put the keyboard away.
            .scrollDismissesKeyboard(.interactively)
            .simultaneousGesture(TapGesture().onEnded { composerFocused = false })
            // Opens at the bottom; history jumps there, a new message glides.
            .defaultScrollAnchor(.bottom)
            .onChange(of: chat.messages.count) { old, new in
                if LiveChatService.animatesScroll(from: old, to: new) {
                    withAnimation(Motion.moving(Motion.toggle)) {
                        proxy.scrollTo(Self.chatBottomAnchor, anchor: .bottom)
                    }
                } else {
                    proxy.scrollTo(Self.chatBottomAnchor, anchor: .bottom)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private static let chatBottomAnchor = "live-chat-bottom"

    // MARK: - Composer

    var composer: some View {
        HStack(spacing: 10) {
            // A photo, video or GIF, sent as its link.
            LiveChatAttachMenu(onLink: insertMedia(_:),
                               onError: { attachFailure = $0 },
                               beforeOpening: { composerFocused = false })

            TextField("Say something…", text: $draft)
                .textFieldStyle(.plain)
                .font(.appSystem(size: 14))
                .focused($composerFocused)
                .onSubmit { sendMessage() }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.controlBackgroundColor)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))

            if configService.activeAccountCanSign {
                Button { showsReactionBar.toggle() } label: {
                    Image(systemName: showsReactionBar ? "face.smiling.inverse" : "face.smiling")
                        .font(.appSystem(size: 18, weight: .semibold))
                        .foregroundColor(.accentText)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showsReactionBar ? "Hide reactions" : "React")
                .accessibilityIdentifier("liveReactToggle")
            }

            if walletState.canZap {
                Button {
                    zapSheet = ZapSheetContext(defaultAmount: configService.config.quickZapSats)
                } label: {
                    Image(systemName: "bolt.fill")
                        .font(.appSystem(size: 16, weight: .bold))
                        .foregroundColor(.orange)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Zap this stream")
            }

            Button {
                sendMessage()
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.appSystem(size: 22))
                    .foregroundColor(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                     ? .secondary : .accentText)
            }
            .buttonStyle(.plain)
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || chat.isSending)
            .accessibilityLabel("Send message")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - Actions

    /// One reaction on the stream: a kind 7 the way a chat line goes (one
    /// tap per 300 ms goes out).
    private func sendReaction(_ emoji: String) {
        guard reactions.allow() else { return }
        Task { _ = await chat.sendReaction(emoji, stream: stream) }
    }

    /// A face in a reaction bubble loads only for the host, the stream's
    /// publisher, you, or someone inside your web: the chat's gate.
    private func reactionFaceOk(_ pubkey: String) -> Bool {
        let always: Set<String> = [stream.hostPubkey, stream.authorPubkey, ConfigService.shared.activeAccountHexPubkey]
        return WebGate.judge(WebGate.Subject(signer: pubkey), in: FeedService.shared.feedGate, reach: .web,
                             always: always) == .inside
    }

    private func sendMessage() {
        let text = draft
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !chat.isSending else { return }
        draft = ""
        Task {
            let sent = await chat.send(text, stream: stream)
            if !sent {
                draft = UnsentWords.back(text, typedSince: draft)
                sendFailure = "It wasn't signed. Your message is back in the box."
            }
        }
    }

    /// The picked file's link goes into the message after anything already
    /// typed, ready to send.
    private func insertMedia(_ url: URL) {
        let link = url.absoluteString
        let typed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = typed.isEmpty ? link : typed + " " + link
    }

    func listenInBackground() {
        // Already the mini player's stream: it plays on as it is.
        if miniPlayer != nil { dismiss(); return }
        #if os(iOS)
        // The same stream still up in PiP would play under the mini player:
        // two copies, out of sync. Closing PiP pauses and mutes it.
        if let url = stream.streamingURL, PiPManager.shared.isShowing(url) {
            PiPManager.shared.stop()
        }
        #endif
        let track = PlayerTrack(
            id: "live:\(stream.address)",
            title: stream.title ?? "Live stream",
            artist: hostName,
            artworkURL: artURL,
            audioURL: stream.streamingURL,
            duration: nil,
            isLive: true,
            hostPubkey: stream.hostPubkey
        )
        let mini = MusicPlayerService.shared
        guard let url = stream.streamingURL, let own = VideoPlayerCache.shared.detach(url) else {
            mini.playLive(stream: stream, item: track)
            return dismiss()
        }
        if own.currentItem == nil || own.currentItem?.status == .failed {
            // Nothing worth keeping: the mini player opens the stream itself.
            own.isMuted = true
            own.pause()
            VideoPlaybackService.shared.invalidateLadder(for: url)
            mini.playLive(stream: stream, item: track)
            return dismiss()
        }
        // One player for the whole trip (Logen 2026-12-16): this window's own,
        // still playing, becomes the mini player's. No second player, no
        // pause, no reload, so no gap and no jump; reopening shares it again.
        // The lock screen goes to the music player, which takes it next.
        VideoNowPlaying.shared.end(player: own)
        VideoPlaybackService.shared.invalidateLadder(for: url)
        mini.adoptLive(own, stream: stream, track: track)
        dismiss()
    }

    /// The stream's picture for the bar, the lock screen and the window's
    /// poster: its image, or the host's avatar in Low data (E4).
    var artURL: URL? {
        LiveArt.url(streamImage: stream.imageURL, preview: stream.previewImageURLs.first,
                    avatar: profile?.pictureURL, lowData: LowDataNow.isOn)
    }

    /// Stops the stream's video once its player has gone. `FullScreenVideoPlayer`
    /// only mutes on the way out, leaving the player in `VideoPlayerCache`,
    /// which suits a feed video the feed cell picks up again — but nothing
    /// picks up a live stream, so it kept downloading video, muted, until three
    /// newer videos pushed it out. That is also under the minimized audio,
    /// which is a separate player. PiP is the one owner allowed to keep it.
    private func releaseVideo() {
        guard let url = stream.streamingURL else { return }
        #if os(iOS)
        if PiPManager.shared.isPiPActive && PiPManager.shared.activeURL == url { return }
        #endif
        VideoPlayerCache.shared.removePlayer(for: url)
        VideoPlaybackService.shared.invalidateLadder(for: url)
    }

    /// A stream zap pays the host named in the event, and carries the stream's
    /// address so the receipt lands in this chat rather than nowhere.
    private func sendZap(amountSats: Int, sheetComment: String = "") {
        guard let lud16 = lightningAddress(for: stream.hostPubkey) else {
            // The sheet has closed: what was typed there waits in the chat box.
            if !sheetComment.isEmpty { draft = UnsentWords.back(sheetComment, typedSince: draft) }
            noLightningAddress = true
            return
        }
        // The sheet's comment box, else what's in the chat box. Nothing typed, nothing sent.
        let words = sheetComment.isEmpty ? draft : sheetComment
        let comment = sheetComment.isEmpty ? ZapComment.content(draft) : sheetComment
        if sheetComment.isEmpty { draft = "" }
        Task {
            do {
                try await ZapService.shared.zapNote(
                    noteId: stream.eventId,
                    notePubkey: stream.hostPubkey,
                    lud16: lud16,
                    amountSats: amountSats,
                    message: comment,
                    addressTag: stream.address
                )
            } catch {
                // Sent and waiting, or not zapped again: the zap pill says so, no alert.
                guard (error as? ZapService.ZapError)?.isQuiet != true else { return }
                zapFailure = error.localizedDescription
                if !comment.isEmpty {
                    draft = UnsentWords.back(words, typedSince: draft)
                    zapFailure = error.localizedDescription + "\n\nYour message is back in the box."
                }
            }
        }
    }

    private func lightningAddress(for pubkey: String) -> String? {
        guard let profile = nostrService.profiles[pubkey] else { return nil }
        return ZapAddress.of(lud16: profile.lud16, lud06: profile.lud06)
    }

    /// The block list is stored as npubs and read back through a bech32 decode,
    /// so handing `blockProfile` a hex pubkey stores an entry that never
    /// matches anything. Convert first, exactly as the note row does.
    private func blockHost() {
        guard let data = Bech32.hexToData(stream.hostPubkey),
              let npub = Bech32.encode(hrp: "npub", data: data) else { return }
        configService.blockProfile(npub)
        nostrService.objectWillChange.send()
        onBlocked?(stream.hostPubkey)
        dismiss()
    }
}
