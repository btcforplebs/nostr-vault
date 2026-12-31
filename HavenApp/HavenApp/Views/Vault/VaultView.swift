import SwiftUI
import PhotosUI

struct VaultView: View {

    @EnvironmentObject var configService: ConfigService
    @EnvironmentObject var nostrService: NostrService
    @EnvironmentObject var relayManager: RelayProcessManager
    /// The news dot, read through relayManager; observed here so it stays live.
    @ObservedObject private var vaultNews = VaultNewsState.shared
    @ObservedObject var vaultSection = VaultSection.shared
    /// Read, not watched: FeedService publishes on every feed and relay
    /// change, and the Vault shows none of it but two counts.
    /// `feedCounts` watches those.
    var feedService: FeedService { FeedService.shared }
    @StateObject var feedCounts = VaultFeedCounts()
    /// The openURL around this tab, for #hashtag links (see nostrLinkAction).
    @Environment(\.openURL) var inheritedOpenURL

    @State var navigationPath = NavigationPath()
    /// The push in flight, for `pushWatched`. A class so marking it does not redraw.
    @State var pushWatch = NotePushWatch()
    /// Whether the search bar is open. While it is, the Vault shows what
    /// the search found in place of its list.
    @State var isSearchActive = false
    @State var searchQueryDraft = ""
    /// Bumped to put the cursor back in the open search bar.
    @State var searchFocusRequest = 0
    @StateObject var vaultSearch = VaultSearchModel()
    /// The Vault opens on "Vault", everything new in one list: the phone,
    /// the iPad and, since the one Vault (MacVaultFold), the Mac.
    @State var viewMode: ViewMode = .activity

    @State var initialLoad = false
    @State var isLoadingMore = false
    @State var contentFilter: ContentFilter = .all
    @State var activityFilter: ActivityFilter = .all
    /// The line under the toolbar after a filter tap.
    @StateObject var filterNote = FilterNoteModel()
    /// A filter tap whose list is still being rebuilt; its note waits for
    /// the count.
    @State var pendingFilterNote: VaultFilterChoice?
    /// Bumped each time a rebuilt list lands, so a waiting note can count it.
    @State var displayPass = 0
    /// Notes, Articles or Highlights. Only the Vault tab's mode menu changes it.
    @State var noteScope: VaultNoteScope = .notes
    /// Articles only: just the recipes.
    @State var recipesOnly = false
    /// Articles or Highlights asked for an older page and got nothing back.
    @State var noOlderPages = VaultOlderPages<VaultNoteScope>()
    @State var isLoadingOlder = false
    /// The Vault tab is showing Media, so none of this view's lists is in sight.
    @State var vaultShowsMedia = false
    @State var likesFilter: LikesFilter = .onMyNotes
    @State var zapsFilter: ZapsFilter = .onMyNotes
    @State var followersFilter: FollowersFilter = .inWeb
    /// The follower ledger, kept with the account it was read for (V-A8).
    @State var heldFollowerSnapshot: AccountOwned<FollowerSnapshot>?

    // Cached display data (computed in background)
    @State var displayNotes: [NostrEvent] = []
    /// The "Vault" list's lines, newest first.
    @State var displayActivity: [VaultActivity] = []
    /// The picture a Vault-list thumbnail opened in the media viewer.
    @State var showingMediaUrl: IdentifiableURL?
    @Namespace var mediaZoom
    @State var activityHasLoadedOnce = false
    /// A fetch has ended for this account: later fetches don't bring
    /// "Loading your vault…" back (VaultLoadingRule).
    @State var vaultFetchSettled = false
    /// Lines newer than this (unix seconds) are new since your last visit.
    @State var activityUnreadSince: Int64 = .max
    /// Lines a notification tap landed on since: seen, while the rest stay new.
    @State var activitySeenLineIds: Set<String> = []
    /// The account chip picked over the Vault list (VaultAccountChips). Nil
    /// is the active account's own list, as with one account.
    @State var accountChip: VaultAccountChip?
    /// A chip just picked whose accounts are still being read: its ring shows,
    /// the list stays as it is until the read lands (no spinner flash).
    @State var pendingAccountChip: VaultAccountChip?
    /// Notes, Likes, Zaps and Followers for the other accounts a chip shows,
    /// read from the device's relay (the active account's come from
    /// nostrService). By account hex.
    @State var otherAccountEvents: [String: [NostrEvent]] = [:]
    @State var otherFollowerSnapshots: [String: FollowerSnapshot] = [:]
    @State var otherPageLoadTask: Task<Void, Never>?
    /// A listed post that is another account's (id to account hex): opening
    /// it switches to that account first, as a Vault line does.
    @State var pageNoteAccount: [String: String] = [:]
    /// The other accounts' Vault lines, by account hex, before filtering.
    @State var otherAccountActivity: [String: [VaultActivity]] = [:]
    /// Per other account: its lines newer than this are new since its last visit.
    @State var otherAccountUnreadSince: [String: Int64] = [:]
    /// The badge counts the shown accounts had when last read or tapped: a
    /// re-read waits for one to go above them (`shownAccountsGotNews`).
    @State var otherAccountSeenCounts: [String: Int] = [:]
    @State var otherAccountLoading = false
    /// Each filter's limit for the other accounts' read; "load more" raises it.
    @State var otherAccountLimit = VaultAccountChips.otherAccountPage
    /// A filter of the last other-account read came back full: older lines
    /// are there to read.
    @State var otherAccountReadFull = false
    @State var otherAccountLoadTask: Task<Void, Never>?
    @State var displayLikedNotes: [NostrEvent] = []
    /// Maps note ID -> list of (reactor pubkey, reaction emoji) tuples
    @State var reactionMap: [String: [(pubkey: String, emoji: String)]] = [:]
    /// Each note's custom-emoji reactions by shortcode, so its row draws
    /// the image instead of a heart (V-A14).
    @State var reactionEmojiMap: [String: [String: CustomEmoji]] = [:]
    /// Maps note ID -> most recent reaction date
    @State var latestReactionDates: [String: Date] = [:]
    @State var displayZappedNotes: [NostrEvent] = []
    /// Maps note ID -> list of (zapper pubkey, amount in sats)
    @State var zapMap: [String: [(pubkey: String, amount: Int64)]] = [:]
    /// The receipts behind `zapMap`, by note, for `ZapNotCheckedLabel`.
    @State var zapReceiptMap: [String: [NostrEvent]] = [:]
    /// Maps note ID -> list of pubkeys who reposted it
    @State var repostMap: [String: [String]] = [:]
    /// Maps note ID -> list of pubkeys who quoted it
    @State var quoteMap: [String: [String]] = [:]

    // Stable loading state so the empty-state message doesn't flash
    // before the display data has been computed at least once per tab.
    @State var notesHasLoadedOnce: Bool = false
    @State var likesHasLoadedOnce: Bool = false
    @State var likesInitialSettled: Bool = false
    @State var likesSettleTask: Task<Void, Never>?
    @State var zapsHasLoadedOnce: Bool = false
    @State var zapsInitialSettled: Bool = false
    @State var zapsSettleTask: Task<Void, Never>?

    // Debounce refreshAll() to prevent rapid-fire resubscriptions
    @State var refreshDebounceTask: Task<Void, Never>?
    // Set when a .full refresh is requested during the debounce window so a
    // later .incremental request can't downgrade it.
    @State var pendingFullRefresh = false

    // New-event notification highlights for mode buttons
    @State var hasNewNotes = false
    @State var hasNewLikes = false
    @State var hasNewZaps = false
    /// The Followers red dot, kept with the account it was worked out for (V-A8).
    @State var heldNewFollowers: AccountOwned<Bool>?
    @State var notificationBaseline: [Int: Int] = [:] // event kind -> count
    @State var hasEstablishedNotificationBaseline = false

    @State var showingNoteId: String?
    /// The row a tapped notification landed on, outlined for a few seconds.
    @State var focusedEventId: String?
    @State var focusTask: Task<Void, Never>?
    /// Non-nil when an iPad split pane owns the note detail column.
    @Environment(\.noteDetailSelection) var noteDetailSelection
    /// The Duo: no floating Vault button (`showsFloatingVaultButton`).
    @Environment(\.dockInCameraStrip) var dockInCameraStrip
    @Environment(\.inVaultTab) var vaultTabHostsMedia
    /// False while this half is hidden under Media, Emoji or the Mac's
    /// dashboard page: its ⌘F stays quiet then.
    @Environment(\.vaultPageShowing) var vaultPageShowing

    /// Opens a note in the split pane's detail column when there is one. On
    /// iPhone it pushes the thread view, as a feed tap does; the Mac keeps
    /// its sheet.
    func openNote(_ id: String) {
        if let noteDetailSelection {
            noteDetailSelection.select(id: id)
        } else {
            #if os(iOS)
            pushWatched(id) { navigationPath.pushNote(id: id) }
            #else
            showingNoteId = id
            #endif
        }
    }

    /// The same, for a row that already holds the note: it draws at once.
    /// Every Vault note row opens through here or `openNote(_ id:)`.
    func openNote(_ note: FeedNote) {
        if let noteDetailSelection {
            noteDetailSelection.select(note)
        } else {
            #if os(iOS)
            pushWatched(note.id) { navigationPath.pushNote(note) }
            #else
            showingNoteId = note.id
            #endif
        }
    }

    #if os(iOS)
    /// Pushes, then checks the pushed screen appeared. If it did not (the
    /// stack had no destination for it, Logen 2026-11-11), the push is taken
    /// back and the note opens in the sheet: never a dead tap or a bare
    /// yellow triangle.
    private func pushWatched(_ id: String, push: () -> Void) {
        let before = navigationPath.count
        push()
        // NotePushGuard turned a double tap away: nothing to watch.
        guard navigationPath.count > before else { return }
        let watch = pushWatch
        watch.landing.began(id)
        Task { @MainActor in
            try? await Task.sleep(for: NotePushLanding.window)
            guard watch.landing.missed(id) else { return }
            if navigationPath.count > before { navigationPath.removeLast() }
            showingNoteId = id
        }
    }
    #endif
    @State var showingProfilePubkey: String?
    @State var maxDisplayedItems: Int = 100
    /// The Vault list's bottom ask, held while a fetch runs (V-A13).
    @State var bottomPaging = VaultBottomPaging()
    @State var isCopied = false
    @State var requestedMissingIds = Set<String>()
    @State var requestedMissingZapNoteIds = Set<String>()
    /// Cache of parsed zap receipt data keyed by receipt event ID.
    /// Avoids re-parsing JSON description tags on every updateDisplayData cycle.
    @State var zapReceiptCache: [String: ParsedZapReceipt] = [:]
    /// Posts you zapped, read from the wallet's payment history (NWC), newest
    /// payment first. Most zap receipts never tag the sender, so relays alone
    /// leave "Given" empty; the wallet knows every zap it paid.
    @State var walletGivenNotes: [NostrEvent] = []
    /// Post id -> sats you paid it, from the same wallet history.
    @State var walletGivenAmounts: [String: Int64] = [:]
    /// Post id -> when you last paid a zap on it (unix seconds).
    @State var walletGivenTimes: [String: Int64] = [:]
    /// Account + wallet the wallet history was read for; nil until it was.
    @State var walletGivenKey: String?
    @State var walletGivenLoading = false

    // Debounce mechanism for updateDisplayData
    @State var updateTask: Task<Void, Never>?
    @State var updateGeneration: Int = 0
    /// When the Vault list on screen started waiting for a read to end
    /// (VaultView+ListSwap); nil while nothing is held.
    @State var listHeldSince: Date?
    @State var showingRelayDashboard = false
    /// The `eventsResetGeneration` the extended zap receipts were fetched in;
    /// nil until the first fetch. A refresh anywhere (this tab, Media) wipes
    /// the receipts pulled from feed relays, so a stale generation refetches.
    @State var zapReceiptsFetchGeneration: Int?
    /// The `eventsResetGeneration` `requestedMissingIds` belongs to.
    @State var likedNotesFetchGeneration: Int?

    // Static regex pattern to avoid recompilation
    /// Scroll target for tapping the Relay tab again.
    static let topAnchor = "vaultTop"
    /// The top of `listContent`, inside every platform's scroll view.
    static let listTopAnchor = "vaultListTop"
    nonisolated static let hexPattern = try! NSRegularExpression(pattern: "[a-f0-9]{64}", options: .caseInsensitive)


    var currentPageTitle: String {
        switch viewMode {
        case .activity:
            return ""
        case .notes:
            switch contentFilter {
            case .all: return ""
            case .mine: return "My Notes"
            case .tagged: return "Notes I'm Tagged In"
            case .whitelist: return "Whitelisted Notes"
            case .outside: return "Replies From Outside Your Network"
            }
        case .media:
            return ""
        case .likes:
            switch likesFilter {
            case .onMyNotes: return "Likes on My Notes"
            case .myLikes: return "Notes I've Liked"
            }
        case .zaps:
            switch zapsFilter {
            case .onMyNotes: return "Zaps on My Notes"
            case .myZaps: return "Notes I've Zapped"
            }
        case .followers:
            switch followersFilter {
            case .inWeb: return "Followers"
            case .outside: return "Followers Outside Your Web"
            }
        case .bookmarks:
            return ""
        }
    }

    // MARK: - Body

    var body: some View {
        #if os(iOS)
        iOSBody
            // ⌘R on an iPad keyboard, while the Vault tab shows the relay half.
            // Here rather than on iOSContent, whose chain is at the type
            // checker's limit.
            .modifier(RefreshesOnTabCommand(tab: 4, isActive: { !VaultSection.shared.showsMedia }) {
                refreshAll(.incremental)
            })
            .modifier(VaultSearchRequestHandler(search: searchVault))
        #else
        viewContent
            .modifier(VaultSearchRequestHandler(search: searchVault))
        #endif
    }

    #if os(iOS)
    /// One view tree on every device: the stack and its destinations are
    /// always there, so no row can be drawn without them, whatever flips the
    /// environment. On iPad the enclosing NoteSplitPane owns the detail
    /// column: rows select into it (`openNote`), nothing pushes here, and
    /// this stack only carries the list's toolbar.
    private var iOSBody: some View {
        NavigationStack(path: $navigationPath) {
            iOSContent
                .navigationTitle("")
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(.hidden, for: .navigationBar)
                .navigationDestination(for: FeedNote.self) { note in
                    NoteDetailView(note: note)
                        .onAppear { pushWatch.landing.landed(note.id) }
                }
                .navigationDestination(for: NotificationNoteRoute.self) { route in
                    NoteDetailViewWrapper(noteId: route.id, pushed: true)
                        .onAppear { pushWatch.landing.landed(route.id) }
                }
        }
        // iPad keeps its sheets for id-only opens, as before: nothing pushes
        // over the list there.
        .environment(\.pushNoteID, noteDetailSelection == nil
            ? PushNoteAction(stack: "vault") { navigationPath.pushNote(id: $0) }
            : nil)
    }
    #endif

    // MARK: - iOS Root Content
    /// Flat content view matching FeedView's rootContent pattern:
    /// toolbar + handlers first, navigation modifiers applied in body.
    private var iOSContent: some View {
        viewContentPlatform
        // Search takes the bar's place: the toolbar steps aside and the
        // search bar opens where its magnifying glass was.
        .safeAreaInset(edge: .top, spacing: 0) {
            if isSearchActive {
                searchBar
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                    .padding(.bottom, 8)
            }
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                leadingToolbarInline
                    .tutorialAnchor(TutorialContent.vaultModes, isActive: showsVaultTutorialAnchors)
                    // No floating Vault button on the Duo: "Tap Vault" points
                    // here, the menu that holds the dashboard.
                    .tutorialAnchor(TutorialContent.vaultRelay,
                                    isActive: showsVaultTutorialAnchors && !showsFloatingVaultButton)
            }
            #if os(iOS)
            ToolbarItem(placement: .navigationBarTrailing) {
                trailingToolbarInline
                    .animation(Motion.toggle, value: viewMode)
            }
            #endif
        }
        #if os(iOS)
        .toolbar(isSearchActive ? .hidden : .automatic, for: .navigationBar)
        #endif
        // The Mac hosts it under its own header (VaultView+Layout).
        #if os(iOS)
        .filterNoteHost(filterNote)
        #endif
        .onChange(of: displayPass) { _, _ in filterListLanded() }
        .onChange(of: activityFilter) { _, _ in
            maxDisplayedItems = 50
            scheduleUpdateDisplayData()
        }
        .onChange(of: viewMode) { _, _ in pendingFilterNote = nil }
        // -- handlers from viewContentBase --
        .onAppear {
            if relayManager.isRunning && !relayManager.isBooting {
                if feedService.followedPubkeys.isEmpty {
                    feedService.refresh()
                }
                let recentlyReconnected: Bool
                if let lastReconnect = nostrService.lastForegroundReconnectTime {
                    recentlyReconnected = Date().timeIntervalSince(lastReconnect) < 3.0
                } else {
                    recentlyReconnected = false
                }
                if nostrService.connectionStatus == "Disconnected" && !recentlyReconnected {
                    refreshAll()
                } else {
                    // Sockets are live: keep them, just ask the embedded relay
                    // to catch up and top up the live subscriptions.
                    refreshAll(.incremental)
                }
                initialLoad = true
                updateDisplayData()
            }
            if !hasEstablishedNotificationBaseline {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                    establishNotificationBaseline()
                }
            }
        }
        .onChange(of: relayManager.isBooting) { _, isBooting in
            if !isBooting && relayManager.isRunning {
                refreshAll()
                // A chip picked while the relay was starting read nothing.
                readOtherAccountsAhead()
                initialLoad = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                    establishNotificationBaseline()
                }
            }
        }
        .onChange(of: relayManager.isRunning) { _, isRunning in
            if isRunning && !relayManager.isBooting {
                refreshAll()
                readOtherAccountsAhead()
                initialLoad = true
            }
        }
        // -- handlers from viewContentWithHandlers --
        .onChange(of: vaultModesWithNews, initial: true) { _, modes in
            if vaultTabHostsMedia { VaultSection.shared.newModes = modes }
        }
        .onReceive(VaultSection.shared.$showsMedia) { vaultShowsMedia = $0 }
        .task(id: firstPageKey) { loadFirstPageInScope() }
        // The Vault tab's red dot: tapping in opens the list it's for, and a
        // list stops counting as new once it's on screen.
        .onChange(of: vaultSection.opensNewActivity, initial: true) { _, opens in
            if opens { openNewActivity() }
        }
        // The Vault tab's hold menu: what it ticks, and the page picked in it.
        .onChange(of: vaultMode, initial: true) { _, mode in
            if vaultTabHostsMedia { vaultSection.listMode = mode }
        }
        .onChange(of: vaultSection.pendingMode, initial: true) { _, mode in
            guard vaultTabHostsMedia, let mode else { return }
            vaultSection.pendingMode = nil
            mode.select()
        }
        .onChange(of: modeInSight, initial: true) { old, mode in
            if let mode { relayManager.markRelayViewed(mode) }
            // The Vault list shows the unread DMs, so it sees them too, as
            // the dashboard does (VaultNewsDot).
            if mode == .activity {
                relayManager.markDMsSeen(unread: DMService.shared.totalUnreadCount)
            }
            if mode == .activity { activityVisit(arriving: true) } else if old == .activity { activityVisit(arriving: false) }
        }
        .onChange(of: relayManager.newActivityModes) { _, _ in
            if let modeInSight { relayManager.markRelayViewed(modeInSight) }
        }
        // A list is marked seen when you leave it as well as when you arrive,
        // so what came in while you watched doesn't light its dot later.
        .onChange(of: watchedMode) { old, new in
            if let old { markTabViewed(old) }
            if let new { markTabViewed(new) }
        }
        .modifier(VaultChangeHandlers(
            viewMode: viewMode,
            likesFilter: likesFilter,
            zapsFilter: zapsFilter,
            contentFilter: contentFilter,
            noteScopeKey: "\(noteScope.rawValue).\(recipesOnly)",
            eventsCount: nostrService.events.count,
            blacklistedNpubs: configService.config.blockedNpubsPerAccount[configService.config.activeAccountNpub.isEmpty ? configService.config.ownerNpub : configService.config.activeAccountNpub] ?? (configService.config.activeAccountNpub.isEmpty ? configService.config.blacklistedNpubs : []),
            activeAccountNpub: configService.config.activeAccountNpub,
            wotCount: feedCounts.wot,
            followCount: feedCounts.follows,
            onResetAndUpdate: {
                maxDisplayedItems = 50
                notesHasLoadedOnce = false
                scheduleUpdateDisplayData()
            },
            onUpdate: { scheduleUpdateDisplayData() },
            onViewModeChange: { newMode in
                updateDisplayData()
                markTabViewed(newMode)
                if newMode == .activity {
                    fetchMoreZapReceipts()
                    refreshFollowers()
                }
                if newMode == .likes {
                    fetchMissingLikedNotes()
                    updateLikesSettleState()
                }
                if newMode == .zaps {
                    fetchMoreZapReceipts()
                    fetchMissingZappedNotes()
                    updateZapsSettleState()
                }
            },
            onEventsChange: {
                scheduleUpdateDisplayData()
                checkForNewNotifications()
                if viewMode == .likes && likesFilter == .myLikes {
                    fetchMissingLikedNotes()
                }
                if viewMode == .zaps {
                    fetchMoreZapReceipts()
                    fetchMissingZappedNotes()
                }
            }
        ))
        .onChange(of: likesFilter) { _, _ in
            likesHasLoadedOnce = false
            likesInitialSettled = false
            updateLikesSettleState()
        }
        .onChange(of: zapsFilter) { _, _ in
            zapsHasLoadedOnce = false
            zapsInitialSettled = false
            updateZapsSettleState()
        }
        .onChange(of: configService.config.zapsOnlyMode) { _, newValue in
            if newValue && viewMode == .likes {
                withAnimation(Motion.toggle) { viewMode = .notes }
            }
        }
        // A full refresh empties the lists back to their first page.
        .onChange(of: nostrService.events.isEmpty) { _, empty in
            if empty { noOlderPages.reset() }
        }
        // Your accounts tagging each other came in or left the list.
        .onChange(of: configService.config.notifyOwnAccountTags) { _, _ in
            scheduleUpdateDisplayData()
            readOtherAccountsAhead(replacing: true)
        }
        .onChange(of: configService.config.activeAccountNpub) { _, _ in
            listSwapAccountSwitched()
            notesHasLoadedOnce = false
            activityHasLoadedOnce = false
            noOlderPages.reset()
            likesHasLoadedOnce = false
            likesInitialSettled = false
            zapsHasLoadedOnce = false
            zapsInitialSettled = false
            zapReceiptsFetchGeneration = nil
            likedNotesFetchGeneration = nil
            zapReceiptCache = [:]
            refreshAll()
        }
        .onChange(of: nostrService.isFetching) { _, fetching in
            if !fetching { vaultFetchSettled = true }
            listSwapReadChanged()
            // The bottom row came on screen during the fetch: page now.
            if !fetching, bottomPaging.fetchEnded(), viewMode == .activity { loadMoreActivity() }
            if viewMode == .likes { updateLikesSettleState() }
            if viewMode == .zaps { updateZapsSettleState() }
        }
        .onChange(of: nostrService.vaultStoreReading) { _, _ in
            listSwapReadChanged()
        }
        .onChange(of: relayManager.isBooting) { _, _ in
            listSwapReadChanged()
            if viewMode == .likes { updateLikesSettleState() }
            if viewMode == .zaps { updateZapsSettleState() }
        }
        // -- handlers from viewContent --
        // The list judges by the web held in memory (V-A9): redraw when it lands.
        .onReceive(webArrivals) { _ in scheduleUpdateDisplayData() }
        .onReceive(NotificationCenter.default.publisher(for: .feedInjectionComplete)) { _ in
            refreshAll(.incremental)
        }
        .onReceive(NotificationCenter.default.publisher(for: .mediaNotFoundChanged)) { _ in
            scheduleUpdateDisplayData()
        }
        .onReceive(NotificationCenter.default.publisher(for: .openRelayDashboard)) { _ in
            showingRelayDashboard = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .havenOpenRelayLikes)) { _ in
            // In Zaps Only mode the Likes tab is hidden — route to Notes instead.
            let target: ViewMode = configService.config.zapsOnlyMode ? .notes : .likes
            withAnimation(Motion.toggle) { viewMode = target }
            if target == .notes { noteScope = .notes; recipesOnly = false }
        }
        .onReceive(NotificationCenter.default.publisher(for: .havenOpenRelayNotes)) { note in
            openNotes(note)
        }
        .onReceive(NotificationCenter.default.publisher(for: .havenOpenRelayZaps)) { open in
            withAnimation(Motion.toggle) { viewMode = .zaps }
            // The Dashboard's zaps page asks for Received or Given.
            if let side = open.object as? ZapsFilter { zapsFilter = side }
        }
        .modifier(OpensBookmarksMode(viewMode: $viewMode))
        .onReceive(NotificationCenter.default.publisher(for: .havenOpenRelayFollowers)) { _ in
            withAnimation(Motion.toggle) { viewMode = .followers }
        }
        .onReceive(NotificationCenter.default.publisher(for: .havenOpenRelayActivity)) { openRelayActivity($0) }
        .sheet(item: Binding<IdentifiableString?>(
            get: { showingProfilePubkey.map { IdentifiableString(id: $0) } },
            set: { showingProfilePubkey = $0?.id }
        )) { p in
            ProfileView(pubkey: p.id, onDismiss: { showingProfilePubkey = nil })
        }
        .sheet(item: Binding<IdentifiableString?>(
            get: { showingNoteId.map { IdentifiableString(id: $0) } },
            set: { showingNoteId = $0?.id }
        )) { noteId in
            NoteDetailViewWrapper(noteId: noteId.id, onDismiss: { showingNoteId = nil })
                .environmentObject(nostrService)
                .environmentObject(configService)
        }
        .sheet(isPresented: $showingRelayDashboard) {
            NavigationView {
                relayDashboardContent
                    .environmentObject(relayManager)
                    .environmentObject(configService)
                    .environmentObject(nostrService)
                    .environmentObject(StatsService.shared)
                    .navigationTitle("")
                    #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbarBackground(.hidden, for: .navigationBar)
                    #endif
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showingRelayDashboard = false }
                        }
                        if vaultTabHostsMedia {
                            ToolbarItem(placement: .principal) {
                                Label(VaultDashboard.title, systemImage: VaultDashboard.symbol)
                                    .labelStyle(.titleAndIcon)
                                    .font(.appSystem(size: 17, weight: .bold, design: .rounded))
                            }
                        }
                    }
            }
        }
    }

    /// The Vault Dashboard, the one dashboard on every platform since the
    /// Mac's relay console went (3.3.0 one Vault).
    var relayDashboardContent: some View {
        VaultDashboardView()
    }
}

/// Holds the Vault's `NotePushLanding` by reference, so marking a push
/// landed from a destination's onAppear does not redraw the Vault.
@MainActor
final class NotePushWatch {
    var landing = NotePushLanding()
}
