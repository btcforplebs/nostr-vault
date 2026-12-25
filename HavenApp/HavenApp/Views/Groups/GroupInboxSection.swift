import SwiftUI

/// The Messages Groups tab (groups rebuild A3; its own tab since Logen
/// 2026-12-03): Join a group at the top, then one row per group in the
/// account's kind 10009 or joined here. Android twin:
/// ui/screens/groups/GroupInboxSection.kt.
struct GroupInboxSection: View {
    @ObservedObject var groups: GroupService
    /// iPad two-pane: rows are selected by tag (`GroupInboxSection.tag`)
    /// into the right pane instead of pushing.
    var selectable = false
    /// Opens the Join a group sheet from the row at the top.
    let onJoin: () -> Void
    /// Opens Create a group (GroupCreateSheet); nil hides the row.
    var onCreate: (() -> Void)? = nil
    @ObservedObject private var seen = GroupSeenStore.shared
    @ObservedObject private var mutes = GroupMuteStore.shared

    static func tag(_ ref: GroupRef) -> String { "group:" + ref.canonicalId }
    /// The Join row's id, for scrolling the tab to its top.
    static let joinRowId = "groups-join"

    var body: some View {
        Section {
            GroupJoinRow(action: onJoin)
                .id(Self.joinRowId)
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                .listRowBackground(Color.platformSecondaryGroupedBackground)
                .listRowSeparator(.hidden)
            if let onCreate, groups.canSign {
                GroupJoinRow(title: "Create a group", systemImage: "person.3.fill", action: onCreate)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .listRowBackground(Color.platformSecondaryGroupedBackground)
                    .listRowSeparator(.hidden)
            }
            ForEach(groups.requested, id: \.ref) { request in
                GroupRequestedRow(request: request, groups: groups)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .listRowBackground(Color.platformSecondaryGroupedBackground)
                    .listRowSeparator(.hidden)
            }
            if groups.entries.isEmpty && groups.requested.isEmpty {
                Text("No groups yet. Ask a group for its link or address to join.")
                    .font(.appSystem(size: 14))
                    .foregroundColor(.secondary)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            ForEach(groups.entries, id: \.ref) { entry in
                let unread = seen.isUnread(entry.ref, account: groups.account, groups: groups)
                let muting = mutes.current(entry.ref, account: groups.account)
                Group {
                    if selectable {
                        GroupRow(entry: entry, groups: groups, unread: unread, muting: muting).tag(Self.tag(entry.ref))
                    } else {
                        NavigationLink(destination: GroupChatView(ref: entry.ref)) {
                            GroupRow(entry: entry, groups: groups, unread: unread, muting: muting)
                        }
                    }
                }
                .contextMenu {
                    Section("Notifications") {
                        GroupMuteMenuItems(ref: entry.ref, account: groups.account)
                    }
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                .listRowBackground(Color.platformSecondaryGroupedBackground)
                .listRowSeparator(.hidden)
            }
        }
    }
}

/// "Join a group" (and "Create a group") at the top of the Groups tab.
private struct GroupJoinRow: View {
    var title: LocalizedStringKey = "Join a group"
    var systemImage = "plus"
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                ZStack {
                    Circle().fill(Color.havenPurple.opacity(0.12))
                    Image(systemName: systemImage)
                        .font(.appSystem(size: 18, weight: .semibold))
                        .foregroundColor(.accentText)
                }
                .frame(width: 52, height: 52)
                Text(title)
                    .font(.appSystem(size: 15, weight: .semibold))
                    .foregroundColor(.accentText)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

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
    @EnvironmentObject var nostrService: NostrService

    private var quiet: Bool { GroupMuteRule.isQuiet(muting, now: GroupMuteStore.now) }

    private var state: GroupService.GroupState? { groups.states[entry.ref] }
    private var last: GroupMessage? { state?.timeline.messages.last }

    var body: some View {
        HStack(spacing: 14) {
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
        guard fold != .shown else { return Self.preview(m.content, profiles: nostrService.profiles) }
        let parts = DMAttachment.split(m.content, withVideos: true, types: m.mediaTypes)
        return GroupWebFold.outsideLine(fold, content: m.content, hasText: !parts.text.isEmpty,
                                        photos: parts.images.count, videos: parts.videos.count)
    }
}

/// A group's picture (kind 39000 `picture`, https only), or a neutral mark.
struct GroupPicture: View {
    let url: URL?
    let size: CGFloat

    var body: some View {
        Group {
            if let url {
                RetryableAsyncImage(url: url, contentMode: .fill, targetSize: CGSize(width: size * 3, height: size * 3),
                                    showsSpinner: false)
            } else {
                ZStack {
                    Color.havenPurple.opacity(0.12)
                    Image(systemName: "person.3.fill")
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
    /// The row's last message: names for mentions, and "Photo" for a photo with no words (GroupPhoto).
    static func preview(_ content: String, profiles: [String: FeedProfile]) -> String {
        let split = DMAttachment.split(content)
        let words = split.images.isEmpty ? content : split.text
        if words.isEmpty { return String(localized: "Photo") }
        return MessageMentions.plain(words, names: MessageMentions.known(in: words, profiles: profiles))
    }
}
