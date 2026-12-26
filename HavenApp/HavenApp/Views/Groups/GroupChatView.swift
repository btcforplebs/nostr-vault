import SwiftUI
import PhotosUI

/// A NIP-29 group's chat (groups rebuild A3): its messages, ours still on
/// the way, and a composer. Each bubble of ours says Sending… until the
/// group's relay takes it, and Not sent with the reason, Try again and
/// Remove when it doesn't. Android twin: ui/screens/groups/GroupChatScreen.kt.
struct GroupChatView: View {
    let ref: GroupRef
    @ObservedObject private var groups = GroupService.shared
    /// Types learnt for bare Blossom links, so they show as photos and videos.
    @ObservedObject private var mediaProbe = ChatMediaTypeProbe.shared
    @EnvironmentObject var nostrService: NostrService
    @State private var draft = ""
    /// The `@Name`s in the draft, sent as nprofile (ChatMentionTokens).
    @State private var mentions = ChatMentionTokens()
    @State private var sending = false
    /// The account this chat was opened as. A switch closes the chat, and Send refuses (DMChatAccountGuard).
    @State private var openedAs: String?
    /// Off screen: a send still running discards the tray when it ends,
    /// and a pick still being read discards what it reads.
    @State private var offScreen = false
    @State private var attachTask: Task<Void, Never>?
    @State private var sendError: String?
    @State private var showingInfo = false
    @State private var showingVoiceRoom = false
    /// A mentioned person's profile, opened from a bubble.
    @State private var showingProfile: IdentifiableString?
    /// A photo or video opened from a bubble.
    @State private var showingMedia: IdentifiableURL?
    @Namespace private var mediaZoom
    /// Photos, videos and vault items waiting to go with the next message (GroupMediaSender).
    @State private var tray = DMAttachmentTray()
    @State private var isDropTargeted = false
    /// "2 of 3" while they upload.
    @State private var sendStage: String?
    /// The message the next one replies to (GroupReply), shown over the box.
    @State private var replyingTo: GroupMessage?
    @State private var width: CGFloat = 360
    /// The message an admin asked to delete for everyone (confirmed first).
    @State private var deleting: GroupMessage?
    /// Messages folded by `GroupWebFold` that were opened with Reveal, for as long as the chat is open.
    @State private var revealed: Set<String> = []
    /// Whether the reader is at the bottom, and what was in the chat at the
    /// last change. A plain class in `@State`, as in DMThreadView: the bottom
    /// marker writes it on every scroll frame, which must not redraw the list.
    @State private var followTracker = FollowTracker()
    @Environment(\.dismiss) private var dismiss

    /// Still one of the active account's groups (left, or another account now: the chat closes).
    private var isListed: Bool { groups.entries.contains { $0.ref == ref } }

    private var items: [GroupChatItem] { groups.chatItems(ref) }
    private var state: GroupService.GroupState? { groups.states[ref] }
    private var canSend: Bool {
        groups.canSign && !sending && !tray.isReading && (!tray.isEmpty || !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let problem = groups.problem(for: ref) {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.appSystem(size: 13))
                    .foregroundColor(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color.orange.opacity(0.12))
            }
            // In voice and Active recently; Join is in the header.
            GroupPresenceStrip(ref: ref, showingRoom: $showingVoiceRoom)
            messages
            composer
        }
        .background(Color.platformWindowBackground.ignoresSafeArea())
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .navigationTitle(groups.displayName(ref))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            // The voice room's Join (or Open) beside ⓘ, where the Join bar used to be.
            ToolbarItem(placement: .automatic) {
                GroupVoiceJoinButton(ref: ref, showingRoom: $showingVoiceRoom)
            }
            ToolbarItem(placement: .automatic) {
                Button { showingInfo = true } label: {
                    Image(systemName: "info.circle")
                        .font(.appSystem(size: 16, weight: .semibold))
                        .foregroundColor(.accentText)
                }
                .help("Group page")
                .accessibilityLabel("Group page")
            }
        }
        .sheet(isPresented: $showingInfo) {
            NavigationStack { GroupInfoView(link: GroupLink(ref: ref)) { showingInfo = false } }
                .environmentObject(nostrService)
                #if os(macOS)
                .frame(minWidth: 440, minHeight: 560)
                #endif
        }
        .sheet(isPresented: $showingVoiceRoom) {
            NavigationStack { GroupVoiceRoomView(ref: ref) }
                .environmentObject(nostrService)
                #if os(macOS)
                .frame(minWidth: 380, minHeight: 460)
                #endif
        }
        .sheet(item: $showingProfile) { p in
            ProfileView(pubkey: p.id, onDismiss: { showingProfile = nil })
                .environmentObject(nostrService)
                .environmentObject(ConfigService.shared)
        }
        .mediaViewer(item: $showingMedia, namespace: mediaZoom)
        .modifier(KeepsGroupDraft(ref: ref, account: groups.account, openedAs: $openedAs, draft: $draft, mentions: $mentions) {
            setAside(for: $0)
            dismiss()
        })
        // A photo or video dragged in from Photos, Finder or Safari goes on
        // the tray, the same as one picked with the + button (as in a DM).
        .onDrop(of: DroppedMedia.acceptedTypes, isTargeted: $isDropTargeted) { providers in
            let fits = DMMultiAttach.accepted(providers, current: tray.items.count, nip04: false)
            guard !sending, !fits.isEmpty else { return false }
            Task { await tray.reading { await attachDropped(fits) } }
            return true
        }
        .dropTargetHighlight(isDropTargeted, cornerRadius: 0)
        #if os(iOS)
        // ⌘V on an iPad keyboard attaches a copied photo, as in a DM thread.
        .modifier(PastesClipboardImage(action: pasteClipboardImage))
        #else
        .modifier(MacPastesClipboardMedia(onFiles: attachPastedFiles, onImage: pasteClipboardImage))
        #endif
        .confirmationDialog("Delete this message for everyone?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible, presenting: deleting) { m in
            Button("Delete for everyone", role: .destructive) {
                Task { if let why = await groups.deleteMessage(m.id, in: ref) { sendError = why } }
            }
        } message: { _ in
            Text("The group's relay removes it for every member.")
        }
        .onAppear {
            groups.start(); markSeen()
            offScreen = false
            GroupChatPresence.shared.appeared(ref)
            takeHeld()
            nostrService.fetchMissingProfiles(for: mentionCandidates)
        }
        .onDisappear { GroupChatPresence.shared.disappeared(ref) }
        // Once the account and its draft are in (KeepsGroupDraft), whichever appears first.
        .onChange(of: openedAs) { _, _ in takeHeld() }
        .onReceive(ChatHeldMessages.shared.$revision.dropFirst().receive(on: DispatchQueue.main)) { _ in takeHeld() }
        // The @ strip offers the members by name, so their profiles are read as the list arrives.
        .onChange(of: state?.members?.count) { _, _ in nostrService.fetchMissingProfiles(for: mentionCandidates) }
        // Read while open: what arrives here never lights the Groups tab dot.
        .onChange(of: state?.timeline.messages.last?.id) { _, _ in markSeen() }
        .onChange(of: isListed) { _, listed in if !listed { dismiss() } }
        .onDisappear {
            offScreen = true
            // A photo still being read when the account changed is kept for the one that picked it.
            if groups.account == openedAs { attachTask?.cancel() }
            // A send under way keeps its files until it ends (it discards them then).
            if !sending { tray.discardAll() }
        }
    }

    /// The relay's member list, or (hidden or not in yet) whoever has posted here.
    private var mentionCandidates: [String] {
        if let members = state?.members, !members.isEmpty { return members.map(\.pubkey) }
        var seen = Set<String>()
        return (state?.timeline.messages ?? []).reversed().map(\.senderPubkey).filter { seen.insert($0).inserted }
    }

    private func openProfile(_ pubkey: String) { showingProfile = IdentifiableString(id: pubkey) }

    /// The loaded message `m` replies to.
    private func parent(of m: GroupMessage) -> GroupMessage? {
        guard let id = m.replyTo else { return nil }
        return state?.timeline.messages.first { $0.id == id }
    }

    /// What the reply strip on `m` shows: its parent's author and first line
    /// (or that it is hidden, while the parent is folded).
    private func quote(for m: GroupMessage, gate: WebGate.Web) -> (name: String, line: String)? {
        guard m.replyTo != nil else { return nil }
        guard let p = parent(of: m) else { return ("Earlier message", "Not loaded") }
        let name = p.isFromMe ? "You" : groups.memberName(p.senderPubkey, profiles: nostrService.profiles)
        return (name, fold(p, gate: gate) == .shown ? GroupReply.preview(p.content, replyTo: p.replyTo) : GroupWebFold.quoteLine)
    }

    /// Whether `m` shows, or waits behind Reveal (GroupWebFold).
    private func fold(_ m: GroupMessage, gate: WebGate.Web) -> GroupWebFold.Fold {
        GroupWebFold.fold(id: m.id, sender: m.senderPubkey, fromMe: m.isFromMe, content: m.content,
                          replyTo: m.replyTo, in: gate, me: groups.account, revealed: revealed)
    }

    private func openMedia(_ url: URL, _ all: [URL]) { showingMedia = IdentifiableURL(url: url, allURLs: all) }

    /// The message's imeta types, then what the probe learnt for its bare links.
    private func mediaTypes(_ m: GroupMessage) -> [String: String] {
        var out = m.mediaTypes
        for url in ChatMediaTypes.unknownBlobLinks(in: m.content, known: out) {
            if let mime = mediaProbe.types[url.absoluteString], !mime.isEmpty { out[url.absoluteString] = mime }
        }
        return out
    }

    private func markSeen() {
        GroupSeenStore.shared.markOpened(ref, account: groups.account, messages: state?.timeline.messages ?? [])
    }

    // MARK: - Messages

    private static let scrollSpace = "groupChatScroll"

    private final class FollowTracker {
        /// The end of the list is on screen. Starts true: a chat opens there.
        var endIsNear = true
        /// Our own scroll down is on its way until then. A tall message or a
        /// quick run of them pushes the end off screen meanwhile, which is not
        /// the reader leaving; their finger or a jump to a quote is (`left`).
        private var headingDownUntil = Date.distantPast
        private var fingerIsDown = false
        var newestID: String?
        var outgoingIDs: Set<String> = []

        func update(markerY: CGFloat, visibleHeight: CGFloat) {
            endIsNear = DMThreadFollow.isNearBottom(bottomMarkerY: markerY, visibleHeight: visibleHeight)
        }

        /// Runs `scroll`, and once more if it landed short: rows the list had
        /// not measured yet can move the end while it runs.
        func headDown(_ scroll: @escaping () -> Void) {
            scroll()
            guard !fingerIsDown else { return }
            let until = Date().addingTimeInterval(0.6)
            headingDownUntil = until
            // Only where a finger is reported (OnFingerScroll): never against one.
            guard #available(iOS 18.0, macOS 15.0, *) else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self, self.headingDownUntil == until, !self.endIsNear else { return }
                self.headingDownUntil = Date().addingTimeInterval(0.6)
                scroll()
            }
        }

        func left() { headingDownUntil = .distantPast }

        func finger(_ down: Bool) {
            fingerIsDown = down
            if down { left() }
        }

        /// Whether the change to `items` scrolls down (DMThreadFollow). A send
        /// of ours counts even when a message with a later clock sorts below it.
        func follows(_ items: [GroupChatItem]) -> Bool {
            var newestIsFromMe = false
            switch items.last {
            case .message(let m): newestIsFromMe = m.isFromMe
            case .outgoing: newestIsFromMe = true
            case nil: break
            }
            // The newest one deleted or removed: what is newest now isn't new.
            if let newestID, !items.contains(where: { $0.id == newestID }) { newestIsFromMe = false }
            let sending = Set(items.compactMap { item -> String? in
                if case .outgoing(let o) = item { return o.id }
                return nil
            })
            let follow = DMThreadFollow.shouldFollow(wasNearBottom: endIsNear || Date() < headingDownUntil,
                                                     previousNewestID: newestID,
                                                     newestID: items.last?.id, newestIsFromMe: newestIsFromMe)
                || !sending.isSubset(of: outgoingIDs)
            newestID = items.last?.id
            outgoingIDs = sending
            return follow
        }
    }

    private var messages: some View {
        GeometryReader { geometry in
            messageList(visibleHeight: geometry.size.height)
        }
    }

    private func messageList(visibleHeight: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 10) {
                    if state?.loaded != true && items.isEmpty {
                        ProgressView().padding(.top, 40)
                    } else if items.isEmpty {
                        Text("No messages yet. Say hello.")
                            .font(.appSystem(size: 14))
                            .foregroundColor(.secondary)
                            .padding(.top, 40)
                    }
                    // Read at draw time, so a follow or a block applies at once.
                    let gate = FeedService.shared.feedGate
                    ForEach(items) { item in
                        bubble(item, gate: gate, proxy: proxy).id(item.id)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                        // Where the end of the list sits on screen, so a new message
                        // only pulls you down when you are already at the bottom.
                        .background {
                            GeometryReader { marker in
                                let y = marker.frame(in: .named(Self.scrollSpace)).minY
                                Color.clear
                                    .onAppear { followTracker.update(markerY: y, visibleHeight: visibleHeight) }
                                    .onChange(of: y) { _, newY in
                                        followTracker.update(markerY: newY, visibleHeight: visibleHeight)
                                    }
                            }
                        }
                        .onDisappear { followTracker.endIsNear = false }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
            .coordinateSpace(name: Self.scrollSpace)
            .modifier(OnFingerScroll { followTracker.finger($0) })
            .defaultScrollAnchor(.bottom)
            // Drag the chat down and the keyboard follows the finger, as in DMs.
            .scrollDismissesKeyboard(.interactively)
            .onAppear { _ = followTracker.follows(items) }
            .onChange(of: items.count) { _, _ in
                guard followTracker.follows(items) else { return }
                followTracker.headDown {
                    withAnimation(Motion.scrollJump) { proxy.scrollTo("bottom", anchor: .bottom) }
                }
            }
        }
    }

    @ViewBuilder
    private func bubble(_ item: GroupChatItem, gate: WebGate.Web, proxy: ScrollViewProxy) -> some View {
        switch item {
        case .message(let m) where fold(m, gate: gate) != .shown:
            let held = fold(m, gate: gate)
            let parts = DMAttachment.split(m.content, withVideos: true, types: m.mediaTypes)
            // Only the name is fetched: its media are not probed until Reveal.
            GroupFoldedRow(fold: held, senderName: groups.memberName(m.senderPubkey, profiles: nostrService.profiles),
                           label: GroupWebFold.label(held, hasText: !parts.text.isEmpty,
                                                     photos: parts.images.count, videos: parts.videos.count),
                           time: m.timestamp, containerWidth: width,
                           onReveal: { withAnimation(.easeInOut(duration: 0.2)) { _ = revealed.insert(m.id) } })
                .onAppear { nostrService.fetchMissingProfiles(for: [m.senderPubkey]) }
        case .message(let m):
            GroupBubble(text: m.content, fromMe: m.isFromMe, sender: m.isFromMe ? nil : m.senderPubkey,
                        senderName: groups.memberName(m.senderPubkey, profiles: nostrService.profiles),
                        profile: nostrService.profiles[m.senderPubkey], time: m.timestamp, state: nil,
                        containerWidth: width, onRetry: nil, onRemove: nil,
                        mentionNames: MessageMentions.known(in: m.content, profiles: nostrService.profiles),
                        onProfile: openProfile,
                        reactions: state?.reactions.chips(on: m.id) ?? [], me: groups.account,
                        myReactions: groups.myReactions(on: m.id, in: ref),
                        onReact: { pick in Task { if let why = await groups.react(pick, to: m, in: ref) { sendError = why } } },
                        onUnreact: { r in Task { if let why = await groups.removeReaction(r.id, in: ref) { sendError = why } } },
                        onDelete: groups.isAdmin(ref) && groups.canSign ? { deleting = m } : nil,
                        mediaTypes: mediaTypes(m), mediaAspects: m.mediaAspects, emoji: m.emoji, onOpenMedia: openMedia, mediaZoom: mediaZoom,
                        onReply: groups.canSign ? { replyingTo = m } : nil,
                        replyTo: m.replyTo, quote: quote(for: m, gate: gate),
                        onQuote: parent(of: m).map { p in {
                            followTracker.left()
                            withAnimation(Motion.scrollJump) { proxy.scrollTo(p.id, anchor: .center) }
                        } })
                // The sender and everyone the words @mention: a group is not sealed, so names may be fetched.
                .onAppear {
                    nostrService.fetchMissingProfiles(for: GroupChatProfiles.wanted(m))
                    mediaProbe.probe(ChatMediaTypes.unknownBlobLinks(in: m.content, known: m.mediaTypes))
                }
        case .outgoing(let o):
            GroupBubble(text: o.text, fromMe: true, sender: nil, senderName: "", profile: nil,
                        time: Date(timeIntervalSince1970: TimeInterval(o.createdAt)), state: o.state,
                        containerWidth: width,
                        onRetry: { groups.retry(o.id) }, onRemove: { groups.discard(o.id) },
                        mentionNames: MessageMentions.known(in: o.text, profiles: nostrService.profiles),
                        onProfile: openProfile, reactions: [], me: groups.account,
                        myReactions: [], onReact: nil, onUnreact: nil, onOpenMedia: openMedia, mediaZoom: mediaZoom)
        }
    }

    // MARK: - Composer

    @ViewBuilder
    private var composer: some View {
        VStack(spacing: 6) {
            if let sendError {
                Text(sendError)
                    .font(.appSystem(size: 12))
                    .foregroundColor(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if groups.canSign {
                if let replyingTo {
                    GroupReplyBar(name: replyingTo.isFromMe ? "yourself"
                                    : groups.memberName(replyingTo.senderPubkey, profiles: nostrService.profiles),
                                  line: GroupReply.preview(replyingTo.content)) { self.replyingTo = nil }
                }
                if let sendStage {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(sendStage).font(.appSystem(size: 13)).foregroundColor(.secondary)
                        Spacer()
                    }
                }
                if !tray.isEmpty || tray.isReading {
                    DMAttachmentRow(items: tray.items, isSending: sending, isReading: tray.isReading) { tray.remove($0) }
                        .padding(.horizontal, -14)
                }
                HStack(alignment: .bottom, spacing: 10) {
                    // One + for several photos and videos, your vault, and Paste Photo (plan §4).
                    ChatAttachMenu(room: tray.room(nip04: false), disabled: sending,
                                   onPicked: { items in attachTask = Task { await tray.reading { await attach(items) } } },
                                   onVault: attachFromVault, onPaste: pasteClipboardImage)
                    messageField
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color.platformSecondaryGroupedBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 22))
                        .overlay(RoundedRectangle(cornerRadius: 22).stroke(Color.borderStrong, lineWidth: 1))
                    Button(action: send) {
                        DMSendButtonLabel(label: .arrow, enabled: canSend)
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                    .accessibilityLabel("Send")
                }
                // @ suggests the group's members; each one mentioned gets a p tag.
                .chatMentionSuggestions(text: $draft, tokens: $mentions, members: mentionCandidates, me: groups.account)
            } else {
                Text(GroupService.readOnly)
                    .font(.appSystem(size: 13))
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
        .padding(.bottom, 14)
        .background(Color.platformWindowBackground)
    }

    /// iOS: the box whose keyboard Paste also takes a copied photo.
    @ViewBuilder private var messageField: some View {
        #if os(iOS)
        ChatPasteTextView(text: $draft, placeholder: "Message…", onPasteMedia: pasteClipboardImage)
        #else
        TextField("Message…", text: $draft, axis: .vertical)
            .textFieldStyle(.plain)
            .lineLimit(1...5)
            .font(.appSystem(size: 15))
            .onSubmit(send)
        #endif
    }

    private func attach(_ picked: [PhotosPickerItem]) async {
        let account = groups.account
        for item in picked {
            switch await DMAttachmentTray.media(from: item) {
            case .success(let media):
                // Left the chat while it was read: its copy goes, nothing is added.
                if groups.account == account, offScreen || Task.isCancelled { media.discard(); continue }
                if !add(media, for: account) { sendError = Self.full; return }
            case .failure(let error):
                sendError = error.message
            }
        }
    }

    private func attachFromVault(_ items: [MediaItem]) {
        for item in items where !tray.add(DMPickedMedia(source: .hosted(ChatHostedMedia(item: item)), preview: nil), nip04: false) {
            sendError = Self.full
            return
        }
    }

    /// Onto the tray, or, when the account changed while it was read, held for
    /// the one that picked it. False when the message is full.
    private func add(_ media: DMPickedMedia, for account: String) -> Bool {
        if groups.account == account { return tray.add(media, nip04: false) }
        ChatHeldMessages.shared.hold(words: nil, items: [media], account: account, chat: ref.canonicalId)
        return true
    }

    private func attachDropped(_ providers: [NSItemProvider]) async {
        let account = groups.account
        for provider in providers {
            switch await DMAttachmentTray.media(from: provider) {
            case .success(let media): if !add(media, for: account) { sendError = Self.full; return }
            case .failure(let error): sendError = error.message
            }
        }
    }

    #if os(macOS)
    private func attachPastedFiles(_ providers: [NSItemProvider]) {
        guard !sending else { return }
        let fits = DMMultiAttach.accepted(providers, current: tray.items.count, nip04: false)
        guard !fits.isEmpty else { sendError = Self.full; return }
        Task { await tray.reading { await attachDropped(fits) } }
    }
    #endif

    private func pasteClipboardImage() {
        guard !sending else { return }
        let account = groups.account
        Task {
            await tray.reading {
                switch await DMAttachmentTray.pasted() {
                case .success(let media)?:
                    // Left the chat, or changed account, while it was read: its copy goes.
                    if offScreen || groups.account != account { return media.discard() }
                    if !tray.add(media, nip04: false) { sendError = Self.full }
                case .failure(let error)?: sendError = error.message
                case nil: sendError = DMAttachmentTray.nothingToPaste
                }
            }
        }
    }

    private static var full: String { "A message holds at most \(DMMultiAttach.maxItems) photos or videos." }

    private func send() {
        guard canSend else { return }
        let account = groups.account
        guard DMChatAccountGuard.maySend(openedAs: openedAs, active: account) else {
            sendError = "You switched account. Open the chat again to send from this one."
            return
        }
        let typed = draft, picked = mentions, parent = replyingTo
        // Each @Name picked from the strip goes out as nostr:nprofile1… (its p tag follows from that).
        let text = picked.resolve(typed, relay: ref.relayURL).content
        let words = ChatFailedWords(typed: typed, mentions: picked, resolved: text)
        let lock = groups.sendLock()
        let replyTags = parent.map {
            GroupReply.tags(parentId: $0.id, parentPubkey: $0.senderPubkey, relay: ref.relayURL, me: groups.account)
        } ?? []
        let media = tray.items
        draft = ""
        ChatComposerClear.afterSend(sent: typed, read: { draft }, clear: { draft = ""; mentions.clear() })
        replyingTo = nil
        sendError = nil
        sending = true
        tray.clearFailures()
        // Whatever didn't go comes back: the words, their @Names and the reply.
        func giveBack(_ why: String) {
            // Left the chat: the words wait for it to open again, and a pill says so.
            if offScreen {
                ChatHeldMessages.shared.hold(words: words, account: lock.account, chat: ref.canonicalId)
                let back = words.isBlank ? "" : " Your text is back in the chat."
                let again = media.isEmpty ? "" : " Attach the photo or video again."
                ErrorNotificationManager.shared.show("Your group message didn't send: \(why)\(back)\(again)")
                return
            }
            sendError = why
            // Ahead of anything typed since, not instead of it.
            (draft, mentions) = words.back(into: draft, mentions: mentions)
            if replyingTo == nil { replyingTo = parent }
        }
        Task {
            if media.isEmpty {
                // A failure before anything went out (not signed, read-only) gives
                // the words back; after that the bubble carries the outcome.
                if let why = await groups.send(text, to: ref, extraTags: replyTags, lock: lock) {
                    if groups.mayGo(lock) { giveBack(why) } else { keepForSender(words, account: lock.account) }
                }
            } else {
                let outcome = await GroupMediaSender(ref: ref, lock: lock).send(media, text: text, extraTags: replyTags) { sendStage = $0 }
                if outcome.sendError != nil || !outcome.failed.isEmpty, !groups.mayGo(lock) {
                    keepForSender(words, account: lock.account)
                } else if !outcome.failed.isEmpty {
                    for (id, why) in outcome.failed { tray.markFailed(id, reason: why) }
                    giveBack("Not sent: \(outcome.failed.count == 1 ? "one item" : "\(outcome.failed.count) items") couldn't be uploaded.")
                } else if let why = outcome.sendError {
                    giveBack(why)
                } else {
                    for item in media {
                        tray.sent(item.id)
                        item.discard()
                    }
                }
            }
            sending = false
            // It went, and the account changed since: anything left on the tray is the sender's.
            if groups.account != lock.account {
                ChatHeldMessages.shared.hold(words: nil, items: tray.takeAll(reason: nil), account: lock.account, chat: ref.canonicalId)
            }
            if offScreen { return tray.discardAll() }
            takeHeld()
        }
    }

    /// The account changed while it was sending: nothing goes out, and the
    /// message waits for this chat to be open as the sender again.
    private func keepForSender(_ words: ChatFailedWords, account: String) {
        let items = tray.takeAll(reason: ChatAccountChanged.message)
        // What was typed since is held already (setAside), or is still in the box.
        ChatHeldMessages.shared.hold(words: words, items: items, account: account, chat: ref.canonicalId, ahead: true)
        ErrorNotificationManager.shared.show(ChatAccountChanged.notice(words: !words.isBlank, items: items.count))
    }

    /// The account changed with the chat open, and it closes (KeepsGroupDraft):
    /// the box, and the tray unless a send is still using it, wait for `old`.
    private func setAside(for old: String) {
        ChatHeldMessages.shared.hold(words: ChatFailedWords(typed: draft, mentions: mentions,
                                                            resolved: mentions.resolve(draft, relay: ref.relayURL).content),
                                     items: sending ? [] : tray.takeAll(reason: nil), account: old, chat: ref.canonicalId)
        draft = ""
        mentions.clear()
        replyingTo = nil
        sendError = nil
    }

    /// Puts back what this group, as this account, couldn't send while its chat was closed.
    private func takeHeld() {
        guard !sending, !offScreen, DMChatAccountGuard.maySend(openedAs: openedAs, active: groups.account),
              let held = ChatHeldMessages.shared.take(account: groups.account, chat: ref.canonicalId) else { return }
        (draft, mentions) = held.back(into: draft, mentions: mentions)
        ChatHeldMessages.shared.keepRest(tray.putBack(held.items), account: groups.account, chat: ref.canonicalId)
    }
}

/// Tells `action` when the reader's own finger, trackpad or wheel starts and
/// stops moving the list. Before iOS 18 / macOS 15 there is no such signal.
private struct OnFingerScroll: ViewModifier {
    let action: (Bool) -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18.0, macOS 15.0, *) {
            content.onScrollPhaseChange { _, phase in action(phase == .interacting) }
        } else {
            content
        }
    }
}
