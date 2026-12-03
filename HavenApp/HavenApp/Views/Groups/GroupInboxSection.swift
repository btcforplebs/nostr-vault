import SwiftUI

/// The Groups section of the Messages inbox, under the 1:1 conversations
/// (groups rebuild A3). One row per group in the account's kind 10009 or
/// joined here. Android twin: ui/screens/groups/GroupInboxSection.kt.
struct GroupInboxSection: View {
    @ObservedObject var groups: GroupService
    /// iPad two-pane: rows are selected by tag (`GroupInboxSection.tag`)
    /// into the right pane instead of pushing.
    var selectable = false

    static func tag(_ ref: GroupRef) -> String { "group:" + ref.canonicalId }

    var body: some View {
        if !groups.entries.isEmpty {
            Section {
                ForEach(groups.entries, id: \.ref) { entry in
                    Group {
                        if selectable {
                            GroupRow(entry: entry, groups: groups).tag(Self.tag(entry.ref))
                        } else {
                            NavigationLink(destination: GroupChatView(ref: entry.ref)) {
                                GroupRow(entry: entry, groups: groups)
                            }
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .listRowBackground(Color.platformSecondaryGroupedBackground)
                    .listRowSeparator(.hidden)
                }
            } header: {
                Text("Groups")
                    .font(.appSystem(size: 13, weight: .semibold))
                    .foregroundColor(.secondary)
            }
        }
    }
}

/// One group: its picture, name, and the last message, or why there is none.
struct GroupRow: View {
    let entry: GroupList10009.Entry
    @ObservedObject var groups: GroupService
    @EnvironmentObject var nostrService: NostrService

    private var state: GroupService.GroupState? { groups.states[entry.ref] }
    private var last: GroupMessage? { state?.timeline.messages.last }

    var body: some View {
        HStack(spacing: 14) {
            GroupPicture(url: state?.info?.pictureURL, size: 52)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(GroupService.displayName(entry, state: state))
                        .font(.appSystem(size: 15, weight: .semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)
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
        if let problem = groups.problem(for: entry.ref) {
            Label(problem, systemImage: "exclamationmark.triangle.fill")
                .foregroundColor(.orange)
        } else if let last {
            Text("\(groups.memberName(last.senderPubkey, profiles: nostrService.profiles)): \(last.content)")
                .foregroundColor(.secondary)
                .onAppear { nostrService.fetchMissingProfiles(for: [last.senderPubkey]) }
        } else if state?.loaded == true {
            Text("No messages yet").foregroundColor(.secondary)
        } else {
            Text("Loading…").foregroundColor(.secondary)
        }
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
