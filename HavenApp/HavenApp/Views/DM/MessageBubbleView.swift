import SwiftUI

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
    var onRetry: (() async -> Void)? = nil
    var onRemove: (() -> Void)? = nil
    /// Settings the bubble draws with (clean mode is read again in the body),
    /// taken when it is made so `==`
    /// (MessageBubbleView+Equatable) sees a change to them.
    var masked = CleanMode.isOn
    var outlined = ConfigService.shared.config.useOLED
    /// Names already known for the people the text mentions (MessageMentions);
    /// in `==`, so a name that loads later redraws the bubble.
    var mentionNames: [String: String] = [:]
    /// Opens a mentioned person's profile.
    var onProfile: ((String) -> Void)? = nil
    /// Reactions on it (kind 7), and the account's pubkey to mark its own.
    var reactions: [ReactionGrouping.Group] = []
    var me: String = ""
    /// Long-press to react (MessageReactionMenu): your own reactions on it,
    /// and what picking or removing one does. Nil: no menu.
    var myReactions: [MessageReaction] = []
    var onReact: ((ReactionPick) -> Void)? = nil
    var onUnreact: ((MessageReaction) -> Void)? = nil
    /// Reply to it (long-press Reply, swipe left; DMReply); nil: no reply.
    var onReply: (() -> Void)? = nil
    /// The message it answers, at its top; a tap scrolls there when it is loaded.
    var quote: DMReplyQuoteText? = nil
    var onQuote: (() -> Void)? = nil
    /// Its photos and videos wait for a tap: the conversation is still a request (RequestMediaGate).
    var mediaWaits = false

    /// The text with its links marked; on a sent (purple) bubble they are
    /// underlined white rather than tinted, so they still read as links.
    static func linked(_ text: String, fromMe: Bool, names: [String: String] = [:]) -> AttributedString {
        var out = MessageLinks.attributed(text, names: names)
        guard fromMe else { return out }
        for run in out.runs where run.link != nil {
            out[run.range].underlineStyle = .single
        }
        return out
    }

    /// The message's photos and videos, and its text without their links.
    private var parts: DMAttachment.Parts {
        DMAttachment.split(MessageLinks.withoutParentCode(message.content, replyTo: message.replyTo), withVideos: true)
    }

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
                Button { onProfile?(message.senderPubkey) } label: {
                    if let profile = profile {
                        AvatarView(url: profile.pictureURL, pubkey: message.senderPubkey, size: 28)
                            .clipShape(Circle())
                    } else {
                        Circle()
                            .fill(Color.secondary.opacity(0.2))
                            .frame(width: 28, height: 28)
                    }
                }
                .buttonStyle(.plain)
                .disabled(onProfile == nil)
                .accessibilityLabel("Open \(senderName ?? profile?.shownName ?? "sender")'s profile")
                .padding(.trailing, 8)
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
                    let linked = MessageLinks.split(split.text)
                    let side = min(240, containerWidth * 0.6)
                    if let quote {
                        GroupReplyQuote(name: quote.name, line: quote.line, fromMe: message.isFromMe, onTap: onQuote)
                            .padding(.horizontal, 6)
                            .padding(.top, 6)
                    }
                    // Locked photos and videos (DMFile) open from their decrypted copy; the swipe list holds only plain links.
                    let openable = (split.images + split.videos).filter { DMFile.parseLink($0.absoluteString) == nil }
                    // In a request, only what was tapped open: the viewer loads its neighbours.
                    let viewable = { openable.filter { !mediaWaits || RequestMediaTaps.has($0, in: message.id) } }
                    ForEach(split.images, id: \.absoluteString) { url in
                        RequestMediaGate(url: url, messageID: message.id, waits: mediaWaits, size: side,
                                         what: DMFile.parseLink(url.absoluteString)?.isImage == false ? "file" : "photo") {
                        if let sealed = DMFile.parseLink(url.absoluteString) {
                            LockedDMPhotoTile(sealed: sealed, size: side, mediaZoom: mediaZoom) { local in
                                onOpenImage?(local, [local])
                            }
                        } else {
                        Button {
                            onOpenImage?(url, viewable())
                        } label: {
                            RetryableAsyncImage(url: url, contentMode: .fill, targetSize: CGSize(width: 600, height: 600))
                                .frame(width: side, height: side)
                                .clipped()
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .mediaZoomSource(url, namespace: mediaZoom)
                        .accessibilityLabel("Photo")
                        }
                        }
                    }
                    ForEach(split.videos, id: \.absoluteString) { url in
                        RequestMediaGate(url: url, messageID: message.id, waits: mediaWaits, size: side, what: "video") {
                        if let sealed = DMFile.parseLink(url.absoluteString) {
                            LockedDMVideoTile(sealed: sealed, size: side, mediaZoom: mediaZoom) { local in
                                onOpenImage?(local, [local])
                            }
                        } else {
                        Button {
                            onOpenImage?(url, viewable())
                        } label: {
                            DMVideoTile(url: url, size: side)
                        }
                        .buttonStyle(.plain)
                        .mediaZoomSource(url, namespace: mediaZoom)
                        }
                        }
                    }

                    if !linked.text.isEmpty || (split.images.isEmpty && split.videos.isEmpty && split.audio.isEmpty && linked.items.isEmpty) {
                        // Links found as in a bio (no markdown read), and a tap
                        // opens the in-app browser by the post-link rules.
                        MessageWords(text: CleanMode.shown(Self.linked(linked.text, fromMe: message.isFromMe, names: mentionNames)), emoji: message.emoji)
                            .font(.appSystem(size: 15))
                            .foregroundColor(message.isFromMe ? .onAccent : .primary)
                            .tint(message.isFromMe ? Color.onAccent : .havenPurple)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .textSelection(.enabled)
                            .environment(\.openURL, OpenURLAction { url in
                                if let pubkey = MessageMentions.profile(from: url) {
                                    onProfile?(pubkey)
                                    return .handled
                                }
                                if MessagePostLinkView.open(url) { return .handled }
                                return InAppBrowser.route(url)
                            })
                    }
                    if !linked.items.isEmpty || !split.audio.isEmpty {
                        VStack(spacing: 6) {
                            LockedAudioRows(links: split.audio)
                            ForEach(linked.items) { MessageLinkItem(item: $0, names: mentionNames, canPay: !mediaWaits) }
                        }
                        .padding(6)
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
                        .padding(.top, linked.text.isEmpty ? 8 : 0)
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
                .messageReactionMenu(enabled: onReact != nil && message.rumorId != nil && message.sendState == nil,
                                     copyText: DMAttachment.copyText(parts), mine: myReactions,
                                     onPick: { onReact?($0) }, onRemove: { onUnreact?($0) }, onReply: onReply)
                // VoiceOver's way to swipe-reply: a named action on the
                // bubble itself (on the row it would merge the bubble).
                .accessibilityActions {
                    if message.sendState == nil, let onReply { Button("Reply", action: onReply) }
                }
                .messageReactionChips(reactions, me: me, fromMe: message.isFromMe)

                DMSendStatusLine(message: message, canRetry: canRetry, onRetry: onRetry, onRemove: onRemove)
            }
            .frame(maxWidth: containerWidth * 0.75, alignment: message.isFromMe ? .trailing : .leading)

            if !message.isFromMe {
                Spacer(minLength: 60)
            }
        }
        .frame(maxWidth: .infinity, alignment: message.isFromMe ? .trailing : .leading)
        // Swipe left for the same Reply the long press offers.
        .swipeToReply(message.sendState == nil ? onReply : nil)
    }
}
