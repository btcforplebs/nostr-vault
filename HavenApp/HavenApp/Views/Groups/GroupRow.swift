import SwiftUI

/// "13m ago", the same on people's rows and groups' rows.
@MainActor
enum InboxTime {
    private static let formatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    static func text(_ date: Date) -> String { formatter.localizedString(for: date, relativeTo: Date()) }
}

/// One group: its picture, name, and the last message, or why there is none.
struct GroupRow: View {
    /// Worked out by `MessagesRelays`; the row redraws when it changes.
    let chat: MessagesChat
    /// A search hit's matched words, shown instead of the last message.
    var match: String? = nil
    /// A tap on the picture (the group's page); nil leaves it part of the row.
    var onPicture: (() -> Void)? = nil
    @EnvironmentObject var nostrService: NostrService
    private var groups: GroupService { .shared }

    private var state: GroupService.GroupState? { groups.states[chat.ref] }
    private var last: GroupMessage? { state?.timeline.messages.last }

    var body: some View {
        HStack(spacing: 14) {
            if let onPicture {
                // Borderless: the row's own tap still opens the chat. VoiceOver
                // gets it as an action of the row, so the row starts with its name.
                Button(action: onPicture) { picture.contentShape(Circle()) }
                    .buttonStyle(.borderless)
                    .accessibilityHidden(true)
            } else {
                picture
            }
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(CleanMode.shown(chat.name))
                        .font(.appSystem(size: 15, weight: chat.unread > 0 ? .bold : .semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    if chat.quiet {
                        let muting = GroupMuteStore.shared.current(chat.ref, account: groups.account)
                        if let symbol = GroupMuteRule.symbol(muting, now: GroupMuteStore.now) {
                            Image(systemName: symbol)
                                .font(.appSystem(size: 12, weight: .semibold))
                                .foregroundColor(.secondary)
                                .accessibilityLabel(GroupMuteStore.summary(muting))
                        }
                    }
                    if chat.voice > 0 { GroupLivePill(participants: state?.voiceParticipants) }
                    Spacer(minLength: 0)
                    if chat.lastAt > 0 {
                        Text(InboxTime.text(Date(timeIntervalSince1970: TimeInterval(chat.lastAt))))
                            .font(.appSystem(size: 12))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .layoutPriority(1)
                    }
                }
                subtitle
                    .font(.appSystem(size: 13))
                    .lineLimit(1)
            }
            UnreadCount(count: chat.unread, quiet: chat.quiet)
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityActions {
            if let onPicture { Button("Group page", action: onPicture) }
        }
    }

    private var picture: some View { GroupPicture(url: chat.pictureURL, size: 52) }

    @ViewBuilder
    private var subtitle: some View {
        if let match {
            Text(CleanMode.shown(match)).foregroundColor(.secondary)
        } else if let problem = chat.problem {
            Label(problem, systemImage: "exclamationmark.triangle.fill")
                .foregroundColor(.orange)
        } else if let last {
            Text("\(groups.memberName(last.senderPubkey, profiles: nostrService.profiles)): \(lastLine(last))")
                .foregroundColor(.secondary)
                .onAppear { nostrService.fetchMissingProfiles(for: [last.senderPubkey]) }
        } else if chat.loaded {
            Text("No messages yet").foregroundColor(.secondary)
        } else {
            Text("Loading…").foregroundColor(.secondary)
        }
    }

    /// The last line: its words, or the fold label for someone outside your
    /// web, as the chat folds it (GroupWebFold, nothing revealed). The gate is
    /// read at draw time, so a follow or a block applies at once.
    private func lastLine(_ m: GroupMessage) -> String {
        let fold = GroupWebFold.fold(id: m.id, sender: m.senderPubkey, fromMe: m.isFromMe, content: m.content,
                                     replyTo: m.replyTo, in: FeedService.shared.feedGate, me: groups.account,
                                     revealed: [])
        guard fold != .shown else { return Self.preview(m, profiles: nostrService.profiles) }
        let parts = DMAttachment.split(m.content, withVideos: true, types: m.mediaTypes)
        return GroupWebFold.outsideLine(fold, content: m.content, hasText: !parts.text.isEmpty,
                                        photos: parts.images.count, videos: parts.videos.count)
    }
}

/// A group's picture (kind 39000 `picture`, https only), or a neutral mark.
struct GroupPicture: View {
    let url: URL?
    let size: CGFloat
    /// The mark when there is no picture.
    var mark = "person.3.fill"

    var body: some View {
        Group {
            if let url {
                RetryableAsyncImage(url: url, contentMode: .fill, targetSize: CGSize(width: size * 3, height: size * 3),
                                    showsSpinner: false)
            } else {
                ZStack {
                    Color.havenPurple.opacity(0.12)
                    Image(systemName: mark)
                        .font(.appSystem(size: size * 0.32, weight: .semibold))
                        .foregroundColor(.accentText)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}

extension GroupRow {
    /// The row's last message in words (MessagePreview): names for mentions, "Photo" for a photo with none.
    static func preview(_ m: GroupMessage, profiles: [String: FeedProfile]) -> String {
        MessagePreview.text(m.content, replyTo: m.replyTo, types: m.mediaTypes, profiles: profiles)
    }
}
