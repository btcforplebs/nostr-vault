import SwiftUI

/// Under the editor of a post started from the Relays feed: where it goes.
/// Read-only (the picker lives on the feed); a tap shows the full list.
struct PostingOnlyToLine: View {
    let relays: [String]
    @State private var expanded = false

    private var hosts: [String] { relays.map(RelaysFeedSelection.host) }

    private var summary: String {
        if relays.isEmpty { return "No relays picked: this post can't be sent" }
        if hosts.count <= 2 || expanded { return "Posting only to " + hosts.joined(separator: ", ") }
        return "Posting only to \(hosts[0]), \(hosts[1]) and \(hosts.count - 2) more"
    }

    var body: some View {
        Button { expanded.toggle() } label: {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: FeedMode.relays.symbolName)
                    .font(.appSystem(size: 12, weight: .semibold))
                    .accessibilityHidden(true)
                Text(summary)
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
        .accessibilityLabel(Text("Posting only to " + hosts.joined(separator: ", ")))
        .accessibilityIdentifier("compose.postingOnlyTo")
    }
}
