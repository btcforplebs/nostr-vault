import SwiftUI

/// What the WoT page's search bar (`VaultSearchBar`) does as you type and
/// press Return. The same as the field it replaced.
extension SearchView {
    /// Every keystroke: clear at once on empty, else search after a short pause.
    func queryChanged(_ query: String) {
        searchDebounceTask?.cancel()
        showsOutside = false
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            searchResults = .empty
            pendingDirectNoteId = nil
            isSearching = false
            globalSources = []
            globalSnapshot = nil
            globalFinished = true
            nostrService.cancelGlobalSearch()
            instantTask?.cancel()
            instantAnswer = nil
            refreshDiscovery(force: true)
            return
        }
        // What this device already holds shows now; the stream follows the pause.
        runInstantSearch(query)
        searchDebounceTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            performSearch(query: query)
            saveRecentSearch(query)
        }
    }

    /// Return. iOS puts the keyboard away. The Mac searches at once instead
    /// of waiting out the pause, and "#bitcoin" opens that hashtag's feed.
    func submitSearch() {
        #if os(iOS)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #else
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.hasPrefix("#"), q.count > 2, !q.dropFirst().contains(where: { $0.isWhitespace || $0 == "#" }),
           let url = HashtagLink.url(for: String(q.dropFirst())) {
            openURL(url)
        } else {
            searchNow()
        }
        #endif
    }
}
