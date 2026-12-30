import SwiftUI

// MARK: - FeedView

struct FeedView: View {
    /// Everything below is read, not observed: `screen` forwards their
    /// changes only while the Feed is on screen (Feed perf review 11-27 #4).
    #if os(macOS)
    /// The Mac window drops FeedView on every page switch (no TabView keeps
    /// it), and a fresh watch meant a fresh row store: every return to Feed
    /// resolved every row and regrouped every thread before its first frame.
    /// One watch for the window keeps the rows; onAppear refreshes them after
    /// the page is up.
    @ObservedObject var screen = FeedScreenWatch.macWindow
    #else
    @StateObject var screen = FeedScreenWatch()
    #endif
    var feedService: FeedService { .shared }
    var relayManager: RelayProcessManager { .shared }
    var configService: ConfigService { .shared }
    var nostrService: NostrService { .shared }
    /// Not observed: the manager publishes every countdown tick (10 a
    /// second), and the whole feed would redraw for each. Only the pill
    /// watches it; the Mac's edit request comes in by `onReceive`.
    var pendingManager: PendingPostManager { .shared }
    var tutorialCenter: TutorialCenter { .shared }
    @State var composeContext: ComposeContext?
    /// The diVine, article or recipe composer, when the post button opens one.
    @State var modeComposer: ModeComposer?
    @State var showingFeedMenuEditor = false
    @State var showingDashboard = false
    @AppStorage(FeedMode.menuOrderKey) private var feedMenuOrder = ""
    @AppStorage(FeedMode.menuHiddenKey) private var feedMenuHidden = ""
    @AppStorage(FeedMenuEntry.starredKey) private var feedMenuStarred: String?
    @AppStorage(FeedMode.menuStarredKey) private var feedMenuLegacyStarred: String?
    /// The starred feeds (and By person) the picker lists; the rest are under "More feeds".
    var menuModes: [FeedMenuEntry] {
        FeedMenuEntry.starred(order: feedMenuOrder, hidden: feedMenuHidden, starred: feedMenuStarred,
                              legacyStarred: feedMenuLegacyStarred)
    }
    /// Every feed and By person, in the reader's order: the "More feeds" list.
    var allMenuModes: [FeedMenuEntry] { FeedMenuEntry.menuOrder(feedMenuOrder) }
    /// The picker's By person choice (Following grouped by author).
    @AppStorage(ByPersonStore.onKey) var byPersonOn = false
    /// The person open in By person, for the New Posts pill's number
    /// (`byPersonFeedView` keeps it).
    @State var byPersonOpen: String?
    @State var showingNoteId: String?
    @State var showingProfileKey: IdentifiableString?
    var fillGuide: FillYourVaultCoordinator { .shared }
    @State var showingMediaUrl: IdentifiableURL?
    @Namespace var mediaZoom
    /// macOS presents the article reader as a sheet; iOS pushes it.
    @State var showingArticle: ArticleRoute?
    var recipeService: RecipeFeedService { .shared }
    var marketplaceService: MarketplaceFeedService { .shared }
    @State var selectedListing: MarketListing?
    var liveService: LiveFeedService { .shared }
    var reelsService: ReelsFeedService { .shared }
    @State var playingStream: LiveStream?
    @State var selectedGridMediaNoteId: String?
    /// The grid viewer's notes travel with the presentation: a separate
    /// `[FeedNote]` state set in the same tap as an `isPresented` flag was
    /// read empty by the sheet's first build, so it opened black.
    @State var gridMediaViewer: GridMediaViewerRoute?
    @State var galleryDragOffset: CGSize = .zero
    @State var isRefreshing = false
    @State var showingGlobalEveryoneWarning = false
    @State var showingTrustLock = false
    /// The note a toolbar tap leaves under the toolbar.
    @StateObject var toolbarNote = FilterNoteModel()
    /// Same warning, raised before Recipes switches to the global set.
    @State var isAtTop: Bool = true
    @State var scrolledNoteID: String?
    @State var threadLineTops = ThreadLineTops()
    /// Rows on screen right now, so switching layouts can keep the post you
    /// were reading in front of you. A plain reference: rows scrolling in and
    /// out must not re-render the feed.
    @State var visibleRows = FeedVisibleRows()
    /// Row to bring back to the top once a layout switch has re-rendered.
    @State var pendingLayoutAnchor: String?
    /// How that scroll moves: with the rows when they reshape, instantly
    /// behind the fade otherwise.
    @State var pendingLayoutAnimation: Animation?
    /// The feed is faded out for an instant while switching to or from
    /// threaded layout.
    @State var layoutFadedOut = false
    @State private var lastScrollOffset: CGFloat = 0
    @State private var isScrollingDown: Bool = false
    /// The Feed stack's path, observed only by `FeedNavStack`; see FeedNavPath.
    @State var nav = FeedNavPath()
    /// Read and set from actions only: a read in `body` would redraw the
    /// whole feed on every push. `body` reads `nav.isAtRoot`.
    var navigationPath: NavigationPath {
        get { nav.path }
        nonmutating set { nav.path = newValue }
    }
    /// Non-nil when an iPad split pane owns the note detail column.
    @Environment(\.noteDetailSelection) var noteDetailSelection
    #if os(iOS)
    @Environment(\.horizontalSizeClass) var horizontalSizeClass
    #endif
    /// Debounce work item for auto-loading pending notes so overlapping
    /// onChange triggers don't queue duplicate applyPendingNotes() calls.
    @State var autoLoadWork: DispatchWorkItem?
    /// True while waiting posts drop in at the top (`dropInPendingNotes`);
    /// rows and thread cards take `NewPostsDropIn.transition` only then.
    @State var newPostsDropping = false
    @State var newPostsDropWork: DispatchWorkItem?
    /// Debounce work item for rebuilding the row data cache to prevent
    /// expensive synchronous operations during active scrolling.
    var cacheRebuildWork: DispatchWorkItem? {
        get { rowStore.cacheRebuildWork }
        nonmutating set { rowStore.cacheRebuildWork = newValue }
    }
    /// Row data and thread grouping (`rowDataCache`, `feedThreads`), held by
    /// reference so view copies don't each keep their own; see FeedRowStore.
    /// Observed through `screen`, so hidden row writes don't redraw.
    var rowStore: FeedRowStore { screen.rowStore }

    /// The note open in place in a thread card (nil = none).
    @State var expandedNoteId: String? = nil
    /// Thread cards whose reply fold is open, by thread root id. Held here
    /// rather than in the card because a LazyVStack discards the `@State` of
    /// a card it scrolls off, which would refold a thread behind your back.
    @State var expandedThreadIds: Set<String> = []

    /// Each shown thread's sort key when it was first shown. Threads keep
    /// that place while the feed is on screen, so a reply doesn't lift its
    /// card from under the reader; `resortThreads()` clears it.
    var frozenThreadKeys: [String: Date] {
        get { rowStore.frozenThreadKeys }
        nonmutating set { rowStore.frozenThreadKeys = newValue }
    }
    var threadRebuildWork: DispatchWorkItem? {
        get { rowStore.threadRebuildWork }
        nonmutating set { rowStore.threadRebuildWork = newValue }
    }
    /// A gap-fill regroup is already queued; see regroupIfGapFilled.
    var gapRegroupScheduled: Bool {
        get { rowStore.gapRegroupScheduled }
        nonmutating set { rowStore.gapRegroupScheduled = newValue }
    }
    /// Popular rank per note id, rebuilt once per `filteredNotes` change.
    /// In the row store, so a rebuild while hidden doesn't redraw.
    var popularRanks: [String: Int] {
        get { rowStore.popularRanks }
        nonmutating set { rowStore.popularRanks = newValue }
    }
    /// The rows' actions, built once (`feedActionsValue`). Its closures only
    /// reach the shared services.
    @State var feedActions = FeedActions.make(feedService: .shared, nostrService: .shared)

    // MARK: - Helper Functions

    /// A tapped name or photo in the feed. While the Fill your feed meter is
    /// up it opens the small profile card, so a new account looks before it
    /// follows; otherwise the full profile.
    func openProfile(_ pubkey: String) {
        let guide = FillYourVaultCoordinator.shared
        if FillYourFeedGuide.opensProfileCard(meterShowing: guide.meterShowing) {
            guide.profileCardPubkey = pubkey
        } else {
            showingProfileKey = IdentifiableString(id: pubkey)
        }
    }

    @ViewBuilder
    func feedNoteRowContent(note: FeedNote, profile: FeedProfile?, rowData: FeedNoteRowData, parentIsNext: Bool) -> some View {
        // A note hidden only by a muted word is a slim row until shown; a
        // thread of them is one row.
        MutedWordRow(noteId: note.id, hidden: feedService.mutedWordNoteIds.contains(note.id),
                     threadId: feedService.mutedThreadFold.threads[note.id]) {
        // The rank sits above the card, clear of the post's time and menu.
        VStack(alignment: .leading, spacing: 6) {
            if let ranked = popularRank(of: note) {
                PopularRankLine(rank: ranked.rank, score: ranked.score)
            }
            FeedNoteRow(
                note: note,
                profile: profile,
                rowData: rowData,
                onReply: {
                    composeContext = ComposeContext(replyTo: feedService.replyTarget(for: note), quoteTo: nil)
                },
                onQuote: {
                    composeContext = ComposeContext(replyTo: nil, quoteTo: feedService.quoteTarget(for: note))
                },
                onProfile: { pubkey in openProfile(pubkey) },
                onMedia: { url, urls in
                    showingMediaUrl = IdentifiableURL(url: url, allURLs: urls)
                },
                showParent: !parentIsNext,
                isReplyToNext: parentIsNext
            )
            .equatable()
        }
        }
        .postListRow(inset: 16, gap: 12)
    }

    var body: some View {
        #if os(iOS)
        feedStack
            .onAppear {
                // Posts that came in while hidden go in now, not 1.5 s
                // into reading (scheduleAutoLoad).
                if screen.show() { autoLoadOnReturn() }
                openNotificationNote()
                FeedActions.refreshEmoji(nostrService: nostrService)
            }
            // Behind another tab (the TabView keeps this view), or on the
            // iPad under a page pushed in the Feed's own stack: stop
            // redrawing for changes nobody sees.
            .onDisappear { screen.hide() }
            .onReceive(NotificationCenter.default.publisher(for: .havenOpenNotificationNote)) { _ in
                openNotificationNote()
            }
            .onReceive(feedService.$filteredNotes, perform: updatePopularRanks)
            .onChange(of: configService.activeAccountHexPubkey) { _, _ in FeedActions.refreshEmoji(nostrService: nostrService) }
            .task(id: feedService.feedMode) { await feedService.refreshWhileOnScreen() }
        #else
        VStack(spacing: 0) {
            macFeedHeader
            Divider()
            rootContent
        }
        .onAppear { FeedActions.refreshEmoji(nostrService: nostrService) }
        .onDisappear { rowStore.builtFor = macRowsKey }
        .onChange(of: configService.activeAccountHexPubkey) { _, _ in FeedActions.refreshEmoji(nostrService: nostrService) }
        .onReceive(feedService.$filteredNotes, perform: updatePopularRanks)
        .task(id: feedService.feedMode) { await feedService.refreshWhileOnScreen() }
        #endif
    }

    #if os(macOS)
    /// What the rows on screen are built for; see FeedRowStore.builtFor.
    var macRowsKey: FeedRowStore.BuiltFor {
        .init(account: configService.activeAccountHexPubkey, mode: feedService.feedMode)
    }
    #endif

    /// Width of the media grid itself, which sets how many tiles fit across.
    /// Zero until measured; the grid reads that as the phone count.
    @State var mediaGridWidth: CGFloat = 0

}

/// The notes the Media grid viewer pages through, captured at the tap.
struct GridMediaViewerRoute: Identifiable {
    let id = UUID()
    let notes: [FeedNote]
}
