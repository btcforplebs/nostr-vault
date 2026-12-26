import SwiftUI

/// Opens the Vault's search on words handed over by the WoT page
/// (`VaultSearchRequest`).
struct VaultSearchRequestHandler: ViewModifier {
    let search: (String) -> Void

    func body(content: Content) -> some View {
        content
            .onAppear(perform: take)
            .onReceive(NotificationCenter.default.publisher(for: .havenOpenVaultSearch)) { _ in take() }
    }

    private func take() {
        if let query = VaultSearchRequest.take() { search(query) }
    }
}

extension VaultView {
    func searchVault(for query: String) {
        // An open post would cover the results.
        if !navigationPath.isEmpty { navigationPath = NavigationPath() }
        openVaultSearch()
        searchQueryDraft = query
        // The bar only hears changes made while it is up.
        runVaultSearch(now: true)
    }
}
