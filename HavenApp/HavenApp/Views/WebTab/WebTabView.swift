import SwiftUI

/// The WoT tab: the web of trust or the relay river, whichever side you left
/// (`WebSideStore`). The iPhone and iPad flip between them at the top right;
/// the Mac's rail has a button for each (`MacRail`).
struct WebTabView: View {
    @ObservedObject private var web = WebSideStore.shared

    var body: some View {
        #if os(iOS)
        // A tab view, so each side appears, disappears and keeps its state as
        // a tab does. Its own bar is hidden: the flip is the way across.
        TabView(selection: .constant(web.side)) {
            WOTTabView()
                .toolbar(.hidden, for: .tabBar)
                .tag(WebSide.trust)
            RelaysTabView()
                .toolbar(.hidden, for: .tabBar)
                .tag(WebSide.relays)
        }
        .toolbar(.hidden, for: .tabBar)
        #else
        switch web.side {
        case .trust: WOTTabView()
        case .relays: RelaysTabView()
        }
        #endif
    }
}
