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
    /// Opens a photo or video in the media viewer; the second argument is all of the message's.
    var onOpenMedia: ((URL, [URL]) -> Void)? = nil
    var mediaZoom: Namespace.ID? = nil
    /// Reply to it (long-press menu); nil hides Reply.
    var onReply: (() -> Void)? = nil
    /// The message it replies to (author, first line), shown at its top; tap scrolls there.
    var quote: (name: String, line: String)? = nil
    var onQuote: (() -> Void)? = nil

    private var parts: (text: String, images: [URL], videos: [URL]) {
        DMAttachment.split(text, withVideos: true, types: mediaTypes)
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
                    .messageReactionMenu(enabled: onReact != nil && state == nil, copyText: parts.text,
                                         mine: myReactions, onPick: { onReact?($0) }, onRemove: { onUnreact?($0) },
                                         onDelete: onDelete, onReply: onReply)
                    .messageReactionChips(reactions, me: me, fromMe: fromMe)
                status
            }
            .frame(maxWidth: containerWidth * 0.75, alignment: fromMe ? .trailing : .leading)
            if !fromMe { Spacer(minLength: 40) }
        }
    }

    /// The photos and videos (a link on its own line, GroupPhoto; or named by imeta) above the words' bubble.
    private var content: some View {
        let split = parts
        let side = min(240, containerWidth * 0.6)
        let all = split.images + split.videos
        return VStack(alignment: fromMe ? .trailing : .leading, spacing: 4) {
            if let quote {
                GroupReplyQuote(name: quote.name, line: quote.line, fromMe: fromMe, onTap: onQuote)
                    .frame(maxWidth: side + 40, alignment: fromMe ? .trailing : .leading)
            }
            if split.images.count > 1 {
                // Several photos: two across, as one block.
                let cell = (side - 4) / 2
                LazyVGrid(columns: [GridItem(.fixed(cell), spacing: 4), GridItem(.fixed(cell), spacing: 4)], spacing: 4) {
                    ForEach(split.images, id: \.absoluteString) { url in photo(url, side: cell, all: all, corner: 8) }
                }
                .frame(width: side)
            } else {
                ForEach(split.images, id: \.absoluteString) { url in photo(url, side: side, all: all, corner: 14) }
            }
            ForEach(split.videos, id: \.absoluteString) { url in
                Button { onOpenMedia?(url, all) } label: {
                    DMVideoTile(url: url, size: side)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain)
                .mediaZoomSource(url, namespace: mediaZoom)
            }
            if !split.text.isEmpty || all.isEmpty {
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

    private func photo(_ url: URL, side: CGFloat, all: [URL], corner: CGFloat) -> some View {
        Button { onOpenMedia?(url, all) } label: {
            RetryableAsyncImage(url: url, contentMode: .fill, targetSize: CGSize(width: 600, height: 600))
                .frame(width: side, height: side)
                .clipShape(RoundedRectangle(cornerRadius: corner))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .mediaZoomSource(url, namespace: mediaZoom)
        .accessibilityLabel("Photo")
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
