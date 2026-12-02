import SwiftUI

extension TrustWebView {
    // MARK: - Search

    /// A post's globe: the trail back to you.
    @ViewBuilder var topRows: some View {
        if crumbs.count > 1 { crumbRow }
    }

    /// The WOT tab's search: the whole global search (Users, Notes,
    /// Hashtags, Links, the who/when filter and the outside-your-web fold),
    /// over the globe while it is open. Picking a person closes it and
    /// turns the globe to them, as a tap on their face would.
    var wotSearchPanel: some View {
        SearchView(wotPick: { pick($0) }, onClose: { closeSearch() })
            // The globe is forced dark; the search reads in the app's own scheme.
            .environment(\.colorScheme, appScheme)
            .background(Color.platformWindowBackground.ignoresSafeArea())
            .transition(.opacity)
    }

    private func pick(_ pubkey: String) {
        closeSearch()
        pubkey == me ? closeCard() : openCard(pubkey)
    }

    /// A search asked for elsewhere (Cmd-F, the widget): open it here.
    func takeSearchRequest() {
        guard isWOTTab, SearchFocusRequest.take() else { return }
        closeCard()
        withAnimation(Motion.fade) { searchOpen = true }
    }

    func closeSearch() {
        withAnimation(Motion.fade) { searchOpen = false }
    }
}
