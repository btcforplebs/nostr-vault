import SwiftUI

/// The top-bar chip on the Relays feed: the relay, or how many. Opens the
/// picker. Sits where Following / Global sits on other feeds.
struct RelaysFeedChip: View {
    @ObservedObject private var store = RelaysFeedStore.shared

    var body: some View {
        Button { store.showingPicker = true } label: {
            HStack(spacing: 4) {
                Text(RelaysFeedSelection.chipTitle(store.selection.selected))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.down")
                    .font(.appSystem(size: 10, weight: .semibold))
            }
            .font(.appSystem(size: 13, weight: .semibold))
            .foregroundColor(Color.accentText)
            .padding(.horizontal, 8)
            .frame(maxWidth: 180, minHeight: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Choose relays")
        .accessibilityLabel(Text("Relays: \(RelaysFeedSelection.chipTitle(store.selection.selected))"))
        .accessibilityHint(Text("Choose which relays this feed reads"))
        .accessibilityIdentifier("relays.chip")
    }
}
