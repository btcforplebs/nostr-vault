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
    ///
    /// It opens and closes as the Vault's search does: the bar
    /// (`VaultSearchBar`) grows out of the magnifying glass with the panel
    /// already behind it, and once its ✕ has folded it back into the icon
    /// the panel fades away.
    var wotSearchPanel: some View {
        SearchView(wotPick: { pick($0) }, onClose: { closeSearch() })
            // The globe is forced dark; the search reads in the app's own scheme.
            .environment(\.colorScheme, appScheme)
            .background(Color.platformWindowBackground.ignoresSafeArea())
            .transition(.opacity)
    }

    /// No animation, as `VaultView.openVaultSearch`: the bar's growth out of
    /// the icon is the one motion. On iPhone and iPad the top bar steps aside
    /// for it (`TrustWebView`).
    func openSearch() {
        closeCard()
        searchOpen = true
    }

    private func pick(_ pubkey: String) {
        closeSearch()
        pubkey == me ? closeCard() : openCard(pubkey)
    }

    /// A search asked for elsewhere (Cmd-F, the widget): open it here.
    func takeSearchRequest() {
        guard isWOTTab, SearchFocusRequest.take() else { return }
        openSearch()
    }

    /// The bar has already folded back into the icon when this runs.
    func closeSearch() {
        withAnimation(Motion.toggle) { searchOpen = false }
    }
}
