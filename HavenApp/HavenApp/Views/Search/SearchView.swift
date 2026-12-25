import SwiftUI
import Combine

// MARK: - SearchView

/// Global search: Users / Notes / Hashtags / Links over this device, your
/// Mac and the search relays, with the who/when filter and the outside-your-
/// web fold. Lives on the WoT page on every Apple screen (`TrustWebView`'s
/// search panel); the Search tab was removed (Logen 2026-12-02).
struct SearchView: View {
    @StateObject var feedService = FeedService.shared
    @EnvironmentObject var relayManager: RelayProcessManager
    @Environment(\.openURL) var openURL
    @EnvironmentObject var configService: ConfigService
    @EnvironmentObject var nostrService: NostrService

    @State var searchQuery: String = ""
    @State var resultTypeFilter: ResultTypeFilter = .all
    /// Who/when filter. Applied to `globalSnapshot` on the device, so a
    /// change never re-asks the relays.
    @State var searchFilter: SearchFilter = .all
    @State var searchResults: SearchResults = .empty
    /// Whether the "from outside your web" fold is open (SearchView+Outside).
    @State var showsOutside = false
    /// The query the fold last opened itself for, so a fold you closed
    /// stays closed while that query's results stream in.
    @State var outsideAutoOpenedFor = ""
    @State var isSearching = false
    @State var searchDebounceTask: Task<Void, Never>?
    @State var showingNoteDetail: FeedNote?
    /// Non-nil when an iPad split pane owns the note detail column.
    @Environment(\.noteDetailSelection) var noteDetailSelection
    @State var showingProfile: String?
    @State var showingMediaUrl: IdentifiableURL?
    @Namespace private var mediaZoom
    @State var pendingDirectNoteId: String?
    @State var recentSearches: [String] = UserDefaults.standard.stringArray(forKey: "recentSearches") ?? []
    @State var cachedTrending: [String] = []
    @State var lastDiscoveryRefresh: Date = .distantPast
    /// Global search: one status per source, streamed with the results.
    @State var globalSources: [GlobalSearchSourceStatus] = []
    /// The latest unfiltered answer, kept so `searchFilter` can be re-applied.
    @State var globalSnapshot: GlobalSearchSnapshot?
    @State var globalFinished = true
    /// The instant pass's answer (SearchView+Instant), and its running task.
    @State var instantAnswer: InstantSearchAnswer?
    @State var instantTask: Task<Void, Never>?
    /// The query the streamed Global search is running for.
    @State var liveQuery = ""
    /// Cancels Global search when this view is really gone. Not `onDisappear`:
    /// that also fires when a result is opened on top, and the search (and the
    /// results already shown) must survive the round trip.
    @StateObject var globalSearchLifetime = GlobalSearchLifetime()
    /// Each bump puts the cursor back in the bar (⌘F, the magnifying glass).
    @State var focusRequest = 0

    /// The WoT page hosts this search (the Search tab is gone, Logen
    /// 2026-12-02): picking a person hands them to the globe instead of
    /// opening their profile, and the start page is Recent + Trending.
    let wotPick: (String) -> Void
    /// Closes the WoT page's search panel.
    let onClose: () -> Void

    init(wotPick: @escaping (String) -> Void, onClose: @escaping () -> Void) {
        self.wotPick = wotPick
        self.onClose = onClose
    }

    /// A person was picked: the WoT page turns its globe to them.
    func openPerson(_ pubkey: String) { wotPick(pubkey) }

    enum ResultTypeFilter: CaseIterable {
        case all, users, notes, hashtags, links

        var label: String {
            switch self {
            case .all: return "All"
            case .users: return "Users"
            case .notes: return "Notes"
            case .hashtags: return "Hashtags"
            case .links: return "Links"
            }
        }

        var icon: String {
            switch self {
            case .all: return "square.grid.2x2"
            case .users: return "person.2"
            case .notes: return "note.text"
            case .hashtags: return "number"
            case .links: return "link"
            }
        }
    }

    struct SearchResults {
        var users: [String: FeedProfile] = [:]
        /// Display order for `users` when it matters (Global search is ranked
        /// own → follows → everyone). Empty: sorted by pubkey.
        var userOrder: [String] = []
        /// People the query matched only outside their names (their bio),
        /// listed below the notes. Not in `users`.
        var bioUsers: [FeedProfile] = []
        var notes: [FeedNote] = []
        /// People and notes from outside your web, folded under one line
        /// (SearchView+Outside), in rank order. Not in `users`.
        var outsideUsers: [FeedProfile] = []
        var outsideBioUsers: [FeedProfile] = []
        var outsideNotes: [FeedNote] = []
        var links: [SearchLink] = []
        var hashtags: [String] = []

        static let empty = SearchResults()

        var isEmpty: Bool {
            users.isEmpty && bioUsers.isEmpty && notes.isEmpty && links.isEmpty && hashtags.isEmpty && !hasOutside
        }

        var hasOutside: Bool { !outsideUsers.isEmpty || !outsideBioUsers.isEmpty || !outsideNotes.isEmpty }

        var orderedUsers: [(key: String, value: FeedProfile)] {
            guard !userOrder.isEmpty else { return users.sorted(by: { $0.key < $1.key }) }
            return userOrder.compactMap { key in users[key].map { (key: key, value: $0) } }
        }

        /// Whether the section the user is currently looking at is empty. The
        /// results as a whole can be non-empty while the selected tab has
        /// nothing in it, and a blank screen in that case reads as a bug.
        func isEmpty(for filter: ResultTypeFilter) -> Bool {
            switch filter {
            case .all: return isEmpty
            case .users: return users.isEmpty && bioUsers.isEmpty && outsideUsers.isEmpty && outsideBioUsers.isEmpty
            case .notes: return notes.isEmpty && outsideNotes.isEmpty
            case .hashtags: return hashtags.isEmpty
            case .links: return links.isEmpty
            }
        }
    }

    struct SearchLink {
        let url: String
        let title: String
        let noteId: String
    }

    var body: some View {
        ZStack {
            Color.platformWindowBackground.ignoresSafeArea()

            VStack(spacing: 0) {
                // The Vault's search bar (VaultSearchBar): it grows out of the
                // magnifying glass and folds back into it on ✕ or Escape, then
                // the panel closes. Placed as the Vault places it.
                VaultSearchBar(text: $searchQuery,
                               prompt: "Search users, notes, hashtags",
                               focusRequest: focusRequest,
                               onSubmit: submitSearch,
                               onClose: onClose)
                    .onChange(of: searchQuery) { _, query in queryChanged(query) }
                    #if os(iOS)
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                    .padding(.bottom, 8)
                    #else
                    .padding(.horizontal)
                    .padding(.vertical, 12)
                    .background(Color.platformSecondaryGroupedBackground)
                    #endif

                // The Vault results' chips, then who/when.
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(ResultTypeFilter.allCases, id: \.self) { filter in
                                    SearchChip(title: filter.label, symbol: filter.icon,
                                               isOn: resultTypeFilter == filter) { resultTypeFilter = filter }
                                }
                            }
                        }
                        .animation(Motion.toggle, value: resultTypeFilter)

                        SearchFilterMenu(scope: $searchFilter, color: .havenPurple)
                    }
                    SearchFilterCaption(scope: $searchFilter, color: .havenPurple)
                        .animation(Motion.toggle, value: searchFilter)
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 12)

                // Results
                if searchQuery.isEmpty {
                    emptyState
                } else {
                    // The source strip stays up from the first key on, so the
                    // list below it never moves, and "no results" waits until
                    // every source is done.
                    VStack(spacing: 0) {
                        if !globalSources.isEmpty {
                            globalSourceStrip
                            Divider()
                        }
                        if !searchResults.isEmpty {
                            resultsContent
                        } else if isSearching || !globalFinished {
                            waitingState
                        } else {
                            noResultsState
                        }
                    }
                }
            }
        }
        #if os(iOS)
        // A tap off the field puts the keyboard away, as before.
        .onTapGesture {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        #endif
        .onChange(of: searchFilter) { _, _ in
            applySearchFilter()
        }
        .sheet(item: Binding<IdentifiableString?>(
            get: { showingProfile.map { IdentifiableString(id: $0) } },
            set: { showingProfile = $0?.id }
        )) { profile in
            ProfileView(pubkey: profile.id, onDismiss: { showingProfile = nil })
                .environmentObject(nostrService)
                .environmentObject(configService)
                #if os(macOS)
                // Without a minimum, a macOS sheet takes its content's ideal size, which
                // for a profile is small enough to be unusable.
                .frame(minWidth: 520, minHeight: 560)
                #endif
        }
        .sheet(item: $showingNoteDetail) { note in
            NavigationStack {
                NoteDetailView(note: note)
                    .navigationDestination(for: FeedNote.self) { detailNote in
                        NoteDetailView(note: detailNote)
                    }
            }
            #if os(macOS)
            .frame(minWidth: 520, minHeight: 560)
            #endif
        }
        .mediaViewer(item: $showingMediaUrl, namespace: mediaZoom)
        .hashtagLinks()
        // Cmd-F with the panel already open: back to the field.
        .onReceive(NotificationCenter.default.publisher(for: .havenFocusSearch)) { _ in
            focusRequest &+= 1
        }
        .onAppear {
            // The bar focuses itself once it has grown out of the icon.
            refreshDiscovery(force: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("BlockedAccountsUpdated"))) { _ in
            // Someone was just blocked (or unblocked): redo the open search so
            // the change shows at once.
            refreshDiscovery(force: true)
            if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                performSearch(query: searchQuery)
            }
        }
        .onReceive(feedService.$notes) { notes in
            // Throttled refresh of the empty state's trending tags as the feed grows.
            refreshDiscovery()

            guard let noteId = pendingDirectNoteId else { return }
            // An naddr waits on a coordinate, which only findNote resolves.
            if let note = notes.first(where: { $0.id == noteId }) ?? feedService.findNote(id: noteId) {
                pendingDirectNoteId = nil
                isSearching = false
                openNote(note)
            }
        }
        .onReceive(feedService.$unavailableNoteIds) { endLookupIfMissing($0) }
        .onReceive(feedService.$parentNotesCache) { cache in
            guard let noteId = pendingDirectNoteId else { return }
            if let note = cache[noteId] ?? feedService.findNote(id: noteId) {
                pendingDirectNoteId = nil
                isSearching = false
                openNote(note)
            }
        }
    }
}

/// Owned by `SearchView` as a `@StateObject`, so it is released only when the
/// view leaves the hierarchy for good — then the Global search it started is
/// stopped. A push or sheet on top keeps it alive.
/// It cancels its own session, not whatever `NostrService` holds, so a new
/// SearchView's search is never stopped by an old one going away.
final class GlobalSearchLifetime: ObservableObject {
    /// Weak: `NostrService` owns the session, and the session's update
    /// closure captures this view — a strong reference here would be a cycle
    /// that keeps this object (and so the search) alive past the view.
    /// Not @Published: setting it must not re-render the view.
    weak var session: GlobalSearchSession?

    deinit {
        session?.cancel()
    }
}
