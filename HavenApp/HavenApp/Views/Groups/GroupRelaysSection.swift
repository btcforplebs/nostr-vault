import SwiftUI

/// "Your group relays" under the Groups list: each relay your groups are
/// on, and the way to its page. Name and picture come from what the group's
/// own connection already read; nothing more is asked for this.
struct GroupRelaysSection: View {
    @ObservedObject var groups: GroupService
    @ObservedObject private var store = RelayPageStore.shared

    var body: some View {
        let relays = GroupRelay.list(groups.entries.map(\.ref))
        if !relays.isEmpty {
            Section {
                VStack(spacing: 0) {
                    ForEach(relays) { relay in
                        Button { GroupPreviewInbox.shared.open(relay: relay.url) } label: { row(relay) }
                            .buttonStyle(.plain)
                        if relay.id != relays.last?.id { Divider().padding(.leading, 66) }
                    }
                }
                .groupPageCard()
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 16, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } header: {
                Text("Your group relays")
                    .font(.appSystem(size: 17, weight: .semibold))
                    .foregroundColor(.primary)
                    .textCase(nil)
            }
        }
    }

    private func row(_ relay: GroupRelay) -> some View {
        HStack(spacing: 14) {
            GroupPicture(url: store.info(relay.url)?.iconURL, size: 36, mark: "server.rack")
            VStack(alignment: .leading, spacing: 3) {
                Text(CleanMode.shown(store.name(relay.url)))
                    .font(.appSystem(size: 15, weight: .semibold))
                    .foregroundColor(.primary)
                Text(relay.line)
                    .font(.appSystem(size: 13))
                    .foregroundColor(.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.appSystem(size: 13, weight: .semibold))
                .foregroundColor(.secondary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
