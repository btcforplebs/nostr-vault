import SwiftUI

#if os(iOS)
/// The feed picker in the top-left of the feed. Equatable on the values it
/// shows, so it does not rebuild for unrelated FeedService changes while open.
struct FeedPickerMenu: View, Equatable {
    let mode: FeedMode
    let connectionStatus: String
    let isCompactWidth: Bool
    /// The starred feeds to list (at most `FeedMenuOrder.starredCap`), in
    /// the reader's order. By person is one of them when starred.
    let modes: [FeedMenuEntry]
    /// Every feed and By person, in the reader's order, for the "More feeds" sheet.
    let allModes: [FeedMenuEntry]
    /// Following grouped by author (By person) is showing.
    let byPerson: Bool
    let onSelect: (FeedMode) -> Void
    let onByPerson: () -> Void
    let onEdit: () -> Void
    let onDashboard: () -> Void
    @State private var showingMore = false

    static func == (lhs: FeedPickerMenu, rhs: FeedPickerMenu) -> Bool {
        lhs.mode == rhs.mode
            && lhs.byPerson == rhs.byPerson
            && lhs.modes == rhs.modes
            && lhs.allModes == rhs.allModes
            && lhs.connectionStatus == rhs.connectionStatus
            && lhs.isCompactWidth == rhs.isCompactWidth
    }

    private var showsByPerson: Bool { byPerson && mode == .following }
    private var current: FeedMenuEntry { showsByPerson ? .byPerson : .feed(mode) }
    private var shownName: String { current.displayName }
    private var shownSymbol: String { current.symbolName }

    private func pick(_ entry: FeedMenuEntry) {
        switch entry {
        case .byPerson: onByPerson()
        case .feed(let picked): onSelect(picked)
        }
    }

    var body: some View {
        Menu {
            Picker(selection: Binding(
                get: { current.rawValue },
                set: { tag in FeedMenuEntry(rawValue: tag).map(pick) }
            )) {
                ForEach(modes, id: \.self) { entry in
                    Label(entry.displayName, systemImage: entry.symbolName)
                        .tag(entry.rawValue)
                }
            } label: {
                EmptyView()
            }
            .pickerStyle(.inline)

            // The last feed row: the picker lists only the starred feeds,
            // so it never runs off the top; the rest are one tap away.
            Button { showingMore = true } label: {
                Label("More feeds", systemImage: "ellipsis.circle")
            }

            Divider()

            // Your network's day. Activity only; feed settings are in Settings > Feed.
            Button(action: onDashboard) {
                Label("Dashboard", systemImage: "square.grid.2x2")
            }

            // Last, at the bottom of the list it edits.
            Button(action: onEdit) {
                Label("Edit Feeds", systemImage: "slider.horizontal.3")
            }
        } label: {
            HStack(spacing: 0) {
                // No glass ring of its own: glassEffect takes touches even
                // with hit testing off, which left the icon the one spot that
                // did not open the menu. Folded, the pill itself is the ring.
                Image(systemName: shownSymbol)
                    .font(.appSystem(size: 15, weight: .semibold))
                    .foregroundColor(.ink)
                    .frame(width: 30, height: 30)

                // Always laid out, only faded: removing it would resize the
                // toolbar item and make the navigation bar relayout mid-fold.
                ChromeFold(anchor: .leading, isEnabled: isCompactWidth) {
                    HStack(spacing: 3) {
                        Text(shownName)
                            .font(.appSystem(size: 17, weight: .bold))
                        Image(systemName: "chevron.down")
                            .font(.appSystem(size: 9, weight: .bold))
                    }
                    .foregroundColor(.ink)
                    .padding(.leading, 8)
                    .padding(.trailing, 12)
                }
            }
            .padding(.leading, 7)
            .padding(.vertical, 7)
            // The toolbar proposes a narrow width; without this the feed
            // name truncates away and only the icon and chevron are left.
            .fixedSize()
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel("Feed: \(shownName)")
        .accessibilityValue(connectionStatus)
        .accessibilityHint("Switch feeds or open the feed dashboard")
        .sheet(isPresented: $showingMore) {
            MoreFeedsSheet(current: current, modes: allModes, starred: Set(modes),
                           onSelect: pick, onEdit: onEdit,
                           onDismiss: { showingMore = false })
        }
    }
}
#endif
