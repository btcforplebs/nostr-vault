import SwiftUI

/// The WoT tab's other side, WoR: your relays as a river (`RelayRiverView`).
/// Framed as `WOTTabView` frames the globe, with My Relays where that has My
/// Web, and + for a relay next to the flip back in the same corner. What its
/// cards' buttons do is here too.
struct RelaysTabView: View {
    @EnvironmentObject var configService: ConfigService
    @Environment(\.floatingTabBarHeight) private var tabBarHeight
    @ObservedObject private var buttonRow = FloatingButtonRow.shared
    @State private var showingMyRelays = false
    @State private var editing: Editing?

    /// The sheet over the river that changes your lists.
    private enum Editing: Identifiable {
        case add(String), remove(RiverSpot)
        var id: String {
            switch self {
            case .add(let url): return "add " + url
            case .remove(let spot): return "remove " + spot.url
            }
        }
    }

    var body: some View {
        NavigationStack {
            RelayRiverView(act: act(_:on:))
                // The river runs under this; its cards sit above the button.
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    Color.clear.frame(height: buttonRow.clearing(tabBarHeight) + buttonRoom)
                }
                .toolbar {
                    #if os(iOS)
                    ToolbarItem(placement: .navigationBarTrailing) {
                        // Padded as the globe's pill, so the flip stays put.
                        ChromeMorphCapsule(alignment: .trailing, isEnabled: false) {
                            HStack(spacing: 4) {
                                addButton
                                WebSideFlip(from: .relays)
                            }
                            .padding(.horizontal, 3)
                            .padding(.vertical, 4)
                        }
                    }
                    .hidingSharedToolbarBackground()
                    #else
                    ToolbarItem(placement: .primaryAction) { addButton }
                    ToolbarItem(placement: .primaryAction) { WebSideFlip(from: .relays) }
                    #endif
                }
        }
        .overlay(alignment: .bottomTrailing) {
            // Shares the row above the tab bar with the music mini player.
            ChromeFold(anchor: .bottomTrailing, holdsItsPlace: false) { myRelaysButton }
                .modifier(FloatingButtonSlot())
                .modifier(OffOtherKeyboards())
        }
        .onReceive(NotificationCenter.default.publisher(for: .composeFromTabBar)) { note in
            // The folded tab bar's button, on this side of the tab.
            guard (note.object as? Int) == DockScreen.wot.tab, WebSideStore.shared.side == .relays else { return }
            showingMyRelays = true
        }
        .sheet(isPresented: $showingMyRelays) {
            RelaysSheet(title: "My Relays").environmentObject(configService)
        }
        .sheet(item: $editing) { editing in
            Group {
                switch editing {
                case .add(let url): RiverAddSheet(address: url)
                case .remove(let spot): RiverRemoveSheet(spot: spot)
                }
            }
            .environmentObject(configService)
        }
        // The tab stays alive: a new account draws its own relays.
        .id(configService.activeAccountHexPubkey)
    }

    private func act(_ action: RiverAction, on spot: RiverSpot) {
        switch action {
        case .messages: GroupChatRoute.show(relay: spot.url)
        case .feed:
            if !RelayFeedVisit.shared.open(spot.url, title: spot.name) {
                ActionToastManager.shared.show(icon: "exclamationmark.triangle.fill", message: RiverEdits.Words.noFeed, tone: .warning)
            }
        case .edit: showingMyRelays = true
        case .add: editing = .add(spot.name)
        case .remove: editing = .remove(spot)
        }
    }

    private var addButton: some View {
        Button { editing = .add("") } label: {
            #if os(iOS)
            Image(systemName: "plus")
                .font(.appSystem(size: 17, weight: .semibold))
                .foregroundColor(.secondary)
                .frame(width: 36, height: IconFilterButton.minHeight)
                .padding(.vertical, IconFilterButton.tapSlop)
                .contentShape(Rectangle())
                .padding(.vertical, -IconFilterButton.tapSlop)
            #else
            Image(systemName: "plus")
            #endif
        }
        #if os(iOS)
        .buttonStyle(.plain)
        #endif
        .help(RiverEdits.Words.add)
        .accessibilityLabel(Text(RiverEdits.Words.add))
    }

    /// The button and the space under it (`FloatingButtonSlot`).
    private var buttonRoom: CGFloat {
        FloatingButtonRow.buttonHeight + (tabBarHeight > 0 ? 6 : 20)
    }

    private var myRelaysButton: some View {
        Button { showingMyRelays = true } label: {
            FloatingCapsuleLabel(title: "My Relays") {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.appSystem(size: 14, weight: .bold))
            }
        }
        .buttonStyle(PressScaleButtonStyle())
        #if os(iOS)
        .hoverEffect(.lift)
        #endif
        .accessibilityLabel(Text("My Relays"))
        .accessibilityHint(Text("Opens your relay settings"))
    }
}
