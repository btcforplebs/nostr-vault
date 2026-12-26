import SwiftUI

/// Over the Relays feed while it shows a relay's special feed
/// (`RelayFeedVisit`): which one, and the way back to your own relays.
struct RelayFeedVisitBar: View {
    @ObservedObject private var visits = RelayFeedVisit.shared
    @ObservedObject private var store = RelaysFeedStore.shared
    @ObservedObject private var config = ConfigService.shared

    var body: some View {
        if let visit = visits.current(account: config.activeAccountHexPubkey, picked: store.selection.selected) {
            HStack(spacing: 10) {
                Text(CleanMode.shown(visit.title))
                    .font(.appSystem(size: 14, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button(visit.before.isEmpty ? "Close" : "Back to your relays") { visits.end() }
                    .font(.appSystem(size: 14, weight: .semibold))
                    .foregroundColor(.accentText)
                    .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.platformSecondaryGroupedBackground))
            .padding(.horizontal, 12)
        }
    }
}
