import SwiftUI

#if os(iOS)
/// The feed picker in the top-left of the feed. Equatable on the values it
/// shows, so it does not rebuild for unrelated FeedService changes while open.
struct FeedPickerMenu: View, Equatable {
    let mode: FeedMode
    let connectionStatus: String
    let isCompactWidth: Bool
    /// The starred feeds to list (at most six), in the reader's order.
    let modes: [FeedMode]
    /// Every feed, in the reader's order, for the "More feeds" sheet.
    let allModes: [FeedMode]
    /// Following grouped by author (By person), listed right after Following.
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
    private var shownName: String { showsByPerson ? ByPersonChoice.title : mode.displayName }
    private var shownSymbol: String { showsByPerson ? ByPersonChoice.symbolName : mode.symbolName }

    var body: some View {
        Menu {
            Picker(selection: Binding(
                get: { showsByPerson ? ByPersonChoice.tag : mode.rawValue },
                set: { tag in
                    if tag == ByPersonChoice.tag { onByPerson() }
                    else if let picked = FeedMode(rawValue: tag) { onSelect(picked) }
                }
            )) {
                ForEach(modes, id: \.self) { mode in
                    Label(mode.displayName, systemImage: mode.symbolName)
                        .tag(mode.rawValue)
                    if mode == .following {
                        Label(ByPersonChoice.title, systemImage: ByPersonChoice.symbolName)
                            .tag(ByPersonChoice.tag)
                    }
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
            MoreFeedsSheet(current: mode, modes: allModes, starred: Set(modes),
                           onSelect: onSelect, onEdit: onEdit,
                           onDismiss: { showingMore = false })
        }
    }
}
#endif
