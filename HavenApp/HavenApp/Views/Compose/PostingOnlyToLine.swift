import SwiftUI

/// Under the editor of a post started from the Relays or Groups feed: where it
/// goes, and which of its relays can't take it.
/// Read-only (the picker lives on the feed); a tap shows the full list.
struct PostingOnlyToLine: View {
    let relays: [String]
    @State private var expanded = false

    private func summary(expanded: Bool) -> String {
        RelaysFeedPost.summary(relays, expanded: expanded, isBlocked: RelayBlocklist.isBlocked)
    }

    var body: some View {
        Button { expanded.toggle() } label: {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: FeedMode.relays.symbolName)
                    .font(.appSystem(size: 12, weight: .semibold))
                    .accessibilityHidden(true)
                Text(summary(expanded: expanded))
                    .font(.appSystem(size: 12))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .foregroundColor(.secondary)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .frame(minHeight: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(summary(expanded: true)))
        .accessibilityIdentifier("compose.postingOnlyTo")
    }
}
