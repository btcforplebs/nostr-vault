import SwiftUI

/// Where the group lives, and its address to copy. A tap opens the relay's page.
struct GroupPageRelayCard: View {
    let ref: GroupRef
    /// Set when the relay's page is what this one was opened from.
    let onBack: (() -> Void)?
    let onLeave: () -> Void
    @ObservedObject private var store = RelayPageStore.shared

    var body: some View {
        GroupPageSection(title: "Relay") {
            if let onBack {
                Button(action: onBack) { row }.buttonStyle(.plain)
            } else {
                NavigationLink {
                    GroupRelayView(relayURL: ref.relayURL, showsDone: false, onLeave: onLeave)
                } label: { row }
                .buttonStyle(.plain)
            }
        }
    }

    private var row: some View {
        HStack(spacing: 12) {
            GroupPageMark(systemImage: "server.rack")
            VStack(alignment: .leading, spacing: 2) {
                Text(CleanMode.shown(store.name(ref.relayURL)))
                    .font(.appSystem(size: 15, weight: .semibold))
                    .lineLimit(1)
                Text(ref.canonicalId)
                    .font(.appSystem(size: 12).monospaced())
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.appSystem(size: 13, weight: .semibold))
                .foregroundColor(.secondary)
                .accessibilityHidden(true)
        }
        .padding(14)
        .contentShape(Rectangle())
        .groupPageCard()
        .contextMenu {
            Button { GroupShareSection.copyAddress(ref) } label: { Label("Copy address", systemImage: "doc.on.doc") }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Opens the relay's page")
    }
}
