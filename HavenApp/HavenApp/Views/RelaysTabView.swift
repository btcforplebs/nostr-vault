import SwiftUI

/// The Relays screen: your relays as a river (`RelayRiverView`), opened from
/// the dock, the iPad rail or the Mac rail. Framed as `WOTTabView` frames
/// the globe, with My Relays where the WOT tab has My Web.
struct RelaysTabView: View {
    @EnvironmentObject var configService: ConfigService
    @Environment(\.floatingTabBarHeight) private var tabBarHeight
    @ObservedObject private var buttonRow = FloatingButtonRow.shared
    @State private var showingMyRelays = false

    var body: some View {
        NavigationStack {
            RelayRiverView()
                // The river runs under this; its cards sit above the button.
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    Color.clear.frame(height: buttonRow.clearing(tabBarHeight) + buttonRoom)
                }
        }
        .overlay(alignment: .bottomTrailing) {
            // Shares the row above the tab bar with the music mini player.
            ChromeFold(anchor: .bottomTrailing, holdsItsPlace: false) { myRelaysButton }
                .modifier(FloatingButtonSlot())
                .modifier(OffOtherKeyboards())
        }
        .onReceive(NotificationCenter.default.publisher(for: .composeFromTabBar)) { note in
            // The folded tab bar's button, on this tab.
            guard (note.object as? Int) == DockScreen.relays.tab else { return }
            showingMyRelays = true
        }
        .sheet(isPresented: $showingMyRelays) {
            RelaysSheet(title: "My Relays").environmentObject(configService)
        }
        // The tab stays alive: a new account draws its own relays.
        .id(configService.activeAccountHexPubkey)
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
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("My Relays"))
        .accessibilityHint(Text("Opens your relay settings"))
    }
}
