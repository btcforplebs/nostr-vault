import SwiftUI

/// WoT and Relays in one slot of the app's tab view. iOS shows five tabs;
/// a sixth pushes the last two into its own "More" list, with a second
/// navigation bar. Nested, each still appears, disappears and keeps its
/// state as a tab does.
struct GlobeTabs: View {
    let selectedTab: Int

    var body: some View {
        TabView(selection: .constant(selectedTab == DockScreen.relays.tab ? DockScreen.relays.tab : DockScreen.wot.tab)) {
            WOTTabView()
                .toolbar(.hidden, for: .tabBar)
                .tag(DockScreen.wot.tab)
            RelaysTabView()
                .toolbar(.hidden, for: .tabBar)
                .tag(DockScreen.relays.tab)
        }
        .toolbar(.hidden, for: .tabBar)
    }

    /// The app's tab view's selection: Relays shows in WoT's slot.
    static func slot(_ selectedTab: Binding<Int>) -> Binding<Int> {
        Binding {
            selectedTab.wrappedValue == DockScreen.relays.tab ? DockScreen.wot.tab : selectedTab.wrappedValue
        } set: { tab in
            if tab == DockScreen.wot.tab, selectedTab.wrappedValue == DockScreen.relays.tab { return }
            selectedTab.wrappedValue = tab
        }
    }
}
