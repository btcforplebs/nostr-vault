import SwiftUI

/// A join request a closed group hasn't answered yet: "Requested · waiting
/// for an admin". Tapping it opens the group's preview, where Cancel request is.
/// Android twin: ui/screens/groups/GroupRequestedRow.kt.
struct GroupRequestedRow: View {
    let request: GroupRequestStore.Request
    @ObservedObject var groups: GroupService

    private var state: GroupService.GroupState? { groups.states[request.ref] }

    var body: some View {
        Button {
            GroupPreviewInbox.shared.open(GroupLink(ref: request.ref))
        } label: {
            HStack(spacing: 14) {
                GroupPicture(url: state?.info?.pictureURL, size: 52)
                    .opacity(0.6)
                VStack(alignment: .leading, spacing: 5) {
                    Text(GroupService.displayName(GroupList10009.Entry(ref: request.ref, name: request.name), state: state))
                        .font(.appSystem(size: 15, weight: .semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    Label("Requested · waiting for an admin", systemImage: "clock")
                        .font(.appSystem(size: 13))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}
