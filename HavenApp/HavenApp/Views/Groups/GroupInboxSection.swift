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
                let row = GroupRow(entry: entry, groups: groups, unread: unread, muting: muting,
                                   onPicture: { GroupPreviewInbox.shared.open(GroupLink(ref: entry.ref), fromList: true) })
                Group {
                    if selectable {
                        row.tag(Self.tag(entry.ref))
                    } else {
                        NavigationLink(destination: GroupChatView(ref: entry.ref)) { row }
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
        GroupRelaysSection(groups: groups)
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
