import SwiftUI

/// A chat bubble: the DM bubble's shape and colours (`MessageBubbleView`),
/// with the sender's name over others' messages, since a group has many.
struct GroupBubble: View {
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
    /// What its links are when their path doesn't say (imeta, or a probed bare Blossom link).
    var mediaTypes: [String: String] = [:]
    /// Each link's width / height from its imeta `dim` (GroupMessage.mediaAspects).
    var mediaAspects: [String: Double] = [:]
    /// The custom emoji its words use.
    var emoji: [CustomEmoji]? = nil
    /// Opens a photo or video in the media viewer; the second argument is all of the message's.
    var onOpenMedia: ((URL, [URL]) -> Void)? = nil
    var mediaZoom: Namespace.ID? = nil
    /// Reply to it (long-press menu, swipe left); nil hides Reply.
    var onReply: (() -> Void)? = nil
    /// The id of the message it replies to (MessageLinks.withoutParentCode).
    var replyTo: String? = nil
    /// The message it replies to (author, first line), shown at its top; tap scrolls there.
    var quote: (name: String, line: String)? = nil
    var onQuote: (() -> Void)? = nil

    private var parts: DMAttachment.Parts {
        DMAttachment.namingFiles(DMAttachment.split(MessageLinks.withoutParentCode(text, replyTo: replyTo),
                                                    withVideos: true, types: mediaTypes))
    }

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
                Button { onProfile(sender) } label: {
                    AvatarView(url: profile?.pictureURL, pubkey: sender, size: 28).clipShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open \(senderName)'s profile")
            }
            VStack(alignment: fromMe ? .trailing : .leading, spacing: 3) {
                if sender != nil, !fromMe {
                    Text(senderName)
                        .font(.appSystem(size: 12, weight: .semibold))
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 6)
                }
                content
                    .messageReactionMenu(enabled: onReact != nil && state == nil, copyText: DMAttachment.copyText(parts),
                                         mine: myReactions, onPick: { onReact?($0) }, onRemove: { onUnreact?($0) },
                                         onDelete: onDelete, onReply: onReply)
                    // VoiceOver's way to swipe-reply: a named action on the
                    // bubble itself (on the row it would merge the bubble).
                    .accessibilityActions {
                        if state == nil, let onReply { Button("Reply", action: onReply) }
                    }
                    .messageReactionChips(reactions, me: me, fromMe: fromMe)
                status
            }
            .frame(maxWidth: containerWidth * 0.75, alignment: fromMe ? .trailing : .leading)
            if !fromMe { Spacer(minLength: 40) }
        }
        // Swipe left for the same Reply the long press offers; not while it is still sending.
        .swipeToReply(state == nil ? onReply : nil)
    }

    /// The photos and videos (a link on its own line, GroupPhoto; or named by imeta) above the words' bubble.
    private var content: some View {
        let split = parts
        let linked = MessageLinks.split(split.text)
        let side = min(240, containerWidth * 0.6)
        let all = split.images + split.videos
        return VStack(alignment: fromMe ? .trailing : .leading, spacing: 4) {
            if let quote {
                GroupReplyQuote(name: quote.name, line: quote.line, fromMe: fromMe, onTap: onQuote)
                    .frame(maxWidth: side + 40, alignment: fromMe ? .trailing : .leading)
            }
            if split.images.count > 1 {
                // Several photos: two across, as one block, cropped square; a tap opens the whole photo.
                let cell = (side - 4) / 2
                LazyVGrid(columns: [GridItem(.fixed(cell), spacing: 4), GridItem(.fixed(cell), spacing: 4)], spacing: 4) {
                    ForEach(split.images, id: \.absoluteString) { url in
                        mediaButton(url, all: all, label: "Photo") {
                            GroupMediaGridCell(url: url, side: cell, animates: animates(url))
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
                .frame(width: side)
            } else {
                // One photo or GIF: its own shape, the bubble's width.
                ForEach(split.images, id: \.absoluteString) { url in
                    mediaButton(url, all: all, label: animates(url) ? "GIF" : "Photo") {
                        GroupMediaPhoto(url: url, width: wide, maxHeight: tall,
                                        hint: ChatMediaTypes.aspect(of: url, in: mediaAspects), animates: animates(url))
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                    }
                }
            }
            ForEach(split.videos, id: \.absoluteString) { url in
                mediaButton(url, all: all, label: "Video") {
                    GroupMediaVideo(url: url, width: wide, maxHeight: tall,
                                    hint: ChatMediaTypes.aspect(of: url, in: mediaAspects))
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                }
            }
            if !linked.text.isEmpty || (all.isEmpty && split.audio.isEmpty && linked.items.isEmpty) {
                MessageWords(text: CleanMode.shown(MessageBubbleView.linked(linked.text, fromMe: fromMe, names: mentionNames)), emoji: emoji)
                    .font(.appSystem(size: 15))
                    .foregroundColor(fromMe ? .onAccent : .primary)
                    .tint(fromMe ? Color.onAccent : .havenPurple)
                    .textSelection(.enabled)
                    .environment(\.openURL, OpenURLAction { url in
                        if let pubkey = MessageMentions.profile(from: url) {
                            onProfile(pubkey)
                            return .handled
                        }
                        if MessagePostLinkView.open(url) { return .handled }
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
            LockedAudioRows(links: split.audio).frame(width: wide)
            ForEach(linked.items) { MessageLinkItem(item: $0, names: mentionNames, canPay: true).frame(width: wide) }
        }
        .opacity(state == nil ? 1 : 0.6)
    }

    /// How wide a lone photo or video is drawn: the bubble's room, less the avatar.
    private var wide: CGFloat { min(320, max(160, containerWidth * 0.75 - (fromMe ? 0 : 36))) }
    /// The tallest a lone photo or video is drawn; a taller one narrows to keep its shape.
    private var tall: CGFloat { min(440, wide * 4 / 3) }

    private func animates(_ url: URL) -> Bool {
        GroupMediaKind.animates(url, mime: mediaTypes[url.absoluteString] ?? mediaTypes[url.deletingPathExtension().absoluteString])
    }

    /// Opens the photo or video (with the message's others) in the media viewer.
    private func mediaButton<Label: View>(_ url: URL, all: [URL], label: String,
                                          @ViewBuilder content: () -> Label) -> some View {
        Button { onOpenMedia?(url, all) } label: { content().contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .mediaZoomSource(url, namespace: mediaZoom)
            .accessibilityLabel(label)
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
