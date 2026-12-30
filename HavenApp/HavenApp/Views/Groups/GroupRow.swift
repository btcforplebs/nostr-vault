import SwiftUI

/// One group: its picture, name, and the last message, or why there is none.
struct GroupRow: View {
    let entry: GroupList10009.Entry
    @ObservedObject var groups: GroupService
    /// Someone wrote since you last opened it (`GroupSeenStore`).
    var unread = false
    /// This group's notification setting (`GroupMuteStore`): a quiet group's
    /// dot is grey and its name carries a bell-slash (or @ for Mentions only).
    var muting: GroupMuteRule.Setting = .on
    /// A search hit's matched words, shown instead of the last message.
    var match: String? = nil
    /// A tap on the picture (the group's page); nil leaves it part of the row.
    var onPicture: (() -> Void)? = nil
    @EnvironmentObject var nostrService: NostrService

    private var quiet: Bool { GroupMuteRule.isQuiet(muting, now: GroupMuteStore.now) }

    private var state: GroupService.GroupState? { groups.states[entry.ref] }
    private var last: GroupMessage? { state?.timeline.messages.last }

    var body: some View {
        HStack(spacing: 14) {
            if let onPicture {
                // Borderless: the row's own tap still opens the chat.
                Button(action: onPicture) { picture.contentShape(Circle()) }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Group page")
            } else {
                picture
            }
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(GroupService.displayName(entry, state: state))
                        .font(.appSystem(size: 15, weight: unread ? .bold : .semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    if let symbol = GroupMuteRule.symbol(muting, now: GroupMuteStore.now) {
                        Image(systemName: symbol)
                            .font(.appSystem(size: 12, weight: .semibold))
                            .foregroundColor(.secondary)
                            .accessibilityLabel(GroupMuteStore.summary(muting))
                    }
                    GroupLivePill(participants: state?.voiceParticipants)
                    Spacer(minLength: 0)
                    if let last {
                        Text(last.timestamp.formatted(.relative(presentation: .numeric)))
                            .font(.appSystem(size: 12))
                            .foregroundColor(.secondary)
                    }
                }
                subtitle
                    .font(.appSystem(size: 13))
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var picture: some View {
        GroupPicture(url: state?.info?.pictureURL, size: 52)
            .overlay(alignment: .topTrailing) {
                if unread {
                    Circle()
                        .fill(quiet ? Color.secondary : Color.havenPurple)
                        .frame(width: 14, height: 14)
                        .overlay(Circle().stroke(Color.platformSecondaryGroupedBackground, lineWidth: 2))
                        .offset(x: 2, y: -1)
                }
            }
    }

    @ViewBuilder
    private var subtitle: some View {
        if let match {
            Text(CleanMode.shown(match)).foregroundColor(.secondary)
        } else if let problem = groups.problem(for: entry.ref) {
            Label(problem, systemImage: "exclamationmark.triangle.fill")
                .foregroundColor(.orange)
        } else if let last {
            Text("\(groups.memberName(last.senderPubkey, profiles: nostrService.profiles)): \(lastLine(last))")
                .foregroundColor(.secondary)
                .onAppear { nostrService.fetchMissingProfiles(for: [last.senderPubkey]) }
        } else if state?.loaded == true {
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
