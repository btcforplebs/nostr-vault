import SwiftUI
import PhotosUI

/// A NIP-29 group's chat (groups rebuild A3): its messages, ours still on
/// the way, and a composer. Each bubble of ours says Sending… until the
/// group's relay takes it, and Not sent with the reason, Try again and
/// Remove when it doesn't. Android twin: ui/screens/groups/GroupChatScreen.kt.
struct GroupChatView: View {
    let ref: GroupRef
    @ObservedObject private var groups = GroupService.shared
    @EnvironmentObject var nostrService: NostrService
    @State private var draft = ""
    @State private var sending = false
    @State private var sendError: String?
    @State private var showingInfo = false
    @State private var showingVoiceRoom = false
    /// A mentioned person's profile, opened from a bubble.
    @State private var showingProfile: IdentifiableString?
    /// A photo picked for the group (GroupPhotoSender): uploading, then sent with the words.
    @State private var photoItem: PhotosPickerItem?
    @State private var sendingPhoto = false
    @State private var width: CGFloat = 360
    /// The message an admin asked to delete for everyone (confirmed first).
    @State private var deleting: GroupMessage?
    @Environment(\.dismiss) private var dismiss

    /// Still one of the active account's groups (left, or another account now: the chat closes).
    private var isListed: Bool { groups.entries.contains { $0.ref == ref } }

    private var items: [GroupChatItem] { groups.chatItems(ref) }
    private var state: GroupService.GroupState? { groups.states[ref] }
    private var canSend: Bool {
        groups.canSign && !sending && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
                .help("Group info")
                .accessibilityLabel("Group info")
            }
        }
        .sheet(isPresented: $showingInfo) {
            NavigationStack { GroupInfoView(ref: ref) }
                .environmentObject(nostrService)
                #if os(macOS)
                .frame(minWidth: 420, minHeight: 480)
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
            nostrService.fetchMissingProfiles(for: mentionCandidates)
        }
        // The @ strip offers the members by name, so their profiles are read as the list arrives.
        .onChange(of: state?.members?.count) { _, _ in nostrService.fetchMissingProfiles(for: mentionCandidates) }
        // Read while open: what arrives here never lights the Groups tab dot.
        .onChange(of: state?.timeline.messages.last?.id) { _, _ in markSeen() }
        .onChange(of: isListed) { _, listed in if !listed { dismiss() } }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            photoItem = nil
            sendPhoto(item)
        }
    }

    /// The relay's member list, or (hidden or not in yet) whoever has posted here.
    private var mentionCandidates: [String] {
        if let members = state?.members, !members.isEmpty { return members.map(\.pubkey) }
        var seen = Set<String>()
        return (state?.timeline.messages ?? []).reversed().map(\.senderPubkey).filter { seen.insert($0).inserted }
    }

    private func openProfile(_ pubkey: String) { showingProfile = IdentifiableString(id: pubkey) }

    private func markSeen() {
        GroupSeenStore.shared.markOpened(ref, account: groups.account, messages: state?.timeline.messages ?? [])
    }

    // MARK: - Messages

    private var messages: some View {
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
                    ForEach(items) { item in
                        bubble(item).id(item.id)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
            .defaultScrollAnchor(.bottom)
            // Drag the chat down and the keyboard follows the finger, as in DMs.
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: items.count) { _, _ in
                withAnimation(Motion.scrollJump) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
    }

    @ViewBuilder
    private func bubble(_ item: GroupChatItem) -> some View {
        switch item {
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
                        onDelete: groups.isAdmin(ref) && groups.canSign ? { deleting = m } : nil)
                // The sender and everyone the words @mention: a group is not sealed, so names may be fetched.
                .onAppear { nostrService.fetchMissingProfiles(for: GroupChatProfiles.wanted(m)) }
        case .outgoing(let o):
            GroupBubble(text: o.text, fromMe: true, sender: nil, senderName: "", profile: nil,
                        time: Date(timeIntervalSince1970: TimeInterval(o.createdAt)), state: o.state,
                        containerWidth: width,
                        onRetry: { groups.retry(o.id) }, onRemove: { groups.discard(o.id) },
                        mentionNames: MessageMentions.known(in: o.text, profiles: nostrService.profiles),
                        onProfile: openProfile, reactions: [], me: groups.account,
                        myReactions: [], onReact: nil, onUnreact: nil)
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
                HStack(alignment: .bottom, spacing: 10) {
                    PhotosPicker(selection: $photoItem, matching: .images) {
                        Group {
                            if sendingPhoto {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "photo")
                                    .font(.appSystem(size: 17, weight: .medium))
                                    .foregroundColor(.accentText)
                            }
                        }
                        .frame(width: 34, height: 34)
                    }
                    .buttonStyle(.plain)
                    .disabled(sendingPhoto || sending)
                    .accessibilityLabel("Send a photo")
                    TextField("Message…", text: $draft, axis: .vertical)
                        .textFieldStyle(.plain)
                        .lineLimit(1...5)
                        .font(.appSystem(size: 15))
                        #if os(macOS)
                        .onSubmit(send)
                        #endif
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
                .chatMentionSuggestions(text: $draft, members: mentionCandidates, me: groups.account,
                                        relay: ref.relayURL)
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

    /// Uploads the picked photo and sends it with whatever is typed.
    private func sendPhoto(_ item: PhotosPickerItem) {
        let text = draft
        draft = ""
        sendError = nil
        sendingPhoto = true
        Task {
            let picked = DMPickedMedia(source: .pickedPhoto(item, isGIF: false), preview: nil)
            if let why = await GroupPhotoSender(ref: ref).send(picked, text: text) {
                sendError = why
                if draft.isEmpty { draft = text }
            }
            sendingPhoto = false
        }
    }

    private func send() {
        guard canSend else { return }
        let text = draft
        draft = ""
        sendError = nil
        sending = true
        Task {
            // A failure before anything went out (not signed, read-only) gives
            // the words back; after that the bubble carries the outcome.
            if let why = await groups.send(text, to: ref) {
                sendError = why
                if draft.isEmpty { draft = text }
            }
            sending = false
        }
    }
}

/// A chat bubble: the DM bubble's shape and colours (`MessageBubbleView`),
/// with the sender's name over others' messages, since a group has many.
private struct GroupBubble: View {
    let text: String
    let fromMe: Bool
    let sender: String?
    let senderName: String
    let profile: FeedProfile?
    let time: Date
    let state: GroupSend.State?
    let containerWidth: CGFloat
    let onRetry: (() -> Void)?
    let onRemove: (() -> Void)?
    let mentionNames: [String: String]
    let onProfile: (String) -> Void
    let reactions: [ReactionGrouping.Group]
    let me: String
    let myReactions: [MessageReaction]
    let onReact: ((ReactionPick) -> Void)?
    let onUnreact: ((MessageReaction) -> Void)?
    var onDelete: (() -> Void)? = nil

    private var shape: UnevenRoundedRectangle {
        fromMe
            ? UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: 18, bottomTrailingRadius: 6, topTrailingRadius: 18)
            : UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: 6, bottomTrailingRadius: 18, topTrailingRadius: 18)
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if fromMe {
                Spacer(minLength: 60)
            } else if let sender {
                AvatarView(url: profile?.pictureURL, pubkey: sender, size: 28).clipShape(Circle())
            }
            VStack(alignment: fromMe ? .trailing : .leading, spacing: 3) {
                if sender != nil, !fromMe {
                    Text(senderName)
                        .font(.appSystem(size: 12, weight: .semibold))
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 6)
                }
                content
                    .messageReactionMenu(enabled: onReact != nil && state == nil, copyText: DMAttachment.split(text).text,
                                         mine: myReactions, onPick: { onReact?($0) }, onRemove: { onUnreact?($0) },
                                         onDelete: onDelete)
                    .messageReactionChips(reactions, me: me, fromMe: fromMe)
                status
            }
            .frame(maxWidth: containerWidth * 0.75, alignment: fromMe ? .trailing : .leading)
            if !fromMe { Spacer(minLength: 40) }
        }
    }

    /// The photos (GroupPhoto: a link on its own line) above the words' bubble.
    private var content: some View {
        let split = DMAttachment.split(text)
        return VStack(alignment: fromMe ? .trailing : .leading, spacing: 4) {
            ForEach(split.images, id: \.absoluteString) { url in
                RetryableAsyncImage(url: url, contentMode: .fill, targetSize: CGSize(width: 600, height: 600))
                    .frame(width: min(240, containerWidth * 0.6), height: min(240, containerWidth * 0.6))
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .accessibilityLabel("Photo")
            }
            if !split.text.isEmpty || split.images.isEmpty {
                Text(CleanMode.shown(MessageBubbleView.linked(split.text, fromMe: fromMe, names: mentionNames)))
                    .font(.appSystem(size: 15))
                    .foregroundColor(fromMe ? .onAccent : .primary)
                    .tint(fromMe ? Color.onAccent : .havenPurple)
                    .textSelection(.enabled)
                    .environment(\.openURL, OpenURLAction { url in
                        if let pubkey = MessageMentions.profile(from: url) {
                            onProfile(pubkey)
                            return .handled
                        }
                        return InAppBrowser.route(url)
                    })
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        Group {
                            if fromMe {
                                LinearGradient(colors: [.havenPurple, .havenPurpleDark],
                                               startPoint: .topLeading, endPoint: .bottomTrailing)
                            } else {
                                Color.platformSecondaryGroupedBackground
                            }
                        }
                    )
                    .clipShape(shape)
            }
        }
        .opacity(state == nil ? 1 : 0.6)
    }

    @ViewBuilder
    private var status: some View {
        Group {
            switch state {
            case .sending?:
                HStack(spacing: 4) {
                    ProgressView().controlSize(.mini)
                    Text("Sending…")
                }
                .foregroundColor(.secondary.opacity(0.8))
            case .failed(let why)?:
                VStack(alignment: .trailing, spacing: 2) {
                    HStack(spacing: 10) {
                        Label("Not sent", systemImage: "exclamationmark.circle.fill").foregroundColor(.red)
                        if let onRetry { Button("Try again", action: onRetry) }
                        if let onRemove { Button("Remove", role: .destructive, action: onRemove) }
                    }
                    .buttonStyle(.borderless)
                    Text(why)
                        .foregroundColor(.secondary.opacity(0.8))
                        .multilineTextAlignment(.trailing)
                }
            default:
                Text(time.formatted(.relative(presentation: .numeric)))
                    .foregroundColor(.secondary.opacity(0.7))
            }
        }
        .font(.appSystem(size: 11))
        .padding(.horizontal, 6)
    }
}
