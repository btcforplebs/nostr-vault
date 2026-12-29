import SwiftUI

/// The Relays screen: your relays as a river (`RelayRiverView`), opened from
/// the dock, the iPad rail or the Mac rail. Framed as `WOTTabView` frames
/// the globe.
struct RelaysTabView: View {
    @EnvironmentObject var configService: ConfigService
    @Environment(\.floatingTabBarHeight) private var tabBarHeight
    @ObservedObject private var buttonRow = FloatingButtonRow.shared

    var body: some View {
        NavigationStack {
            RelayRiverView()
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    Color.clear.frame(height: buttonRow.clearing(tabBarHeight))
                }
        }
        // The tab stays alive: a new account draws its own relays.
        .id(configService.activeAccountHexPubkey)
    }
}
