import Foundation

/// What the GIF picker holds for one source: the results of one search, page
/// by page.
struct GifSearchResults: Equatable {
    /// The search these results answer.
    var query = ""
    private(set) var items: [GifItem] = []
    private(set) var revealed = 0
    private(set) var nextPage = 0
    private(set) var reachedEnd = false
    private(set) var errorMessage: String?
    /// A request for `query` has come back. Until it has, an empty grid means
    /// "nothing asked for yet", not "nothing found": the search runs on
    /// return, so the field is full long before the grid is.
    private(set) var hasSearched = false

    init(query: String = "") { self.query = query }

    /// Shows `step` more of what is already here. False when it all shows.
    mutating func revealMore(_ step: Int) -> Bool {
        guard revealed < items.count else { return false }
        revealed = min(revealed + step, items.count)
        return true
    }

    mutating func asking() { errorMessage = nil }

    mutating func failed(_ message: String) {
        errorMessage = message
        hasSearched = true
    }

    /// A later page can hand back GIFs already here: those are left out, and
    /// a page of nothing new is the end.
    mutating func add(_ page: [GifItem], number: Int, paging: Bool, step: Int) {
        hasSearched = true
        errorMessage = nil
        let known = Set(items.map(\.id))
        let fresh = page.filter { !known.contains($0.id) }
        items += fresh
        reachedEnd = !paging || fresh.isEmpty
        nextPage = number + 1
        revealed = min(revealed + step, items.count)
    }
}
