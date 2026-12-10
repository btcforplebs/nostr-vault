package com.nostrvault.ui.screens.feed

import com.nostrvault.ui.components.ZapFlight
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.snapshots.SnapshotStateMap
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.FeedLayoutMode
import com.nostrvault.data.model.FeedMode
import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.MediaFeedMode
import com.nostrvault.data.model.NoteStats
import com.nostrvault.data.model.FeedThread
import com.nostrvault.data.model.FeedThreadGrouping
import com.nostrvault.data.model.FeedThreadOrderFreeze
import com.nostrvault.data.model.FeedThreadReplies
import com.nostrvault.data.model.mutedFor
import com.nostrvault.service.feedMuteCheck
import com.nostrvault.data.model.PopularFilter
import com.nostrvault.data.model.Reel
import com.nostrvault.data.model.ReelsScope
import com.nostrvault.service.LiveFeedService
import com.nostrvault.service.MarketplaceFeedService
import com.nostrvault.service.ReelsFeedService
import com.nostrvault.service.FeedService
import com.nostrvault.service.dvmHasMore
import com.nostrvault.service.NostrService
import com.nostrvault.service.deleteNote
import com.nostrvault.service.ScrollPosition
import com.nostrvault.service.ZapSendService
import com.nostrvault.service.removeNote
import com.nostrvault.service.retryMissingNote
import com.nostrvault.service.loadFeedThreadReplies
import com.nostrvault.service.setPopularFilter
import com.nostrvault.service.FeedFilterEngine
import com.nostrvault.ui.components.PopularRank
import com.nostrvault.ui.notification.NotificationManager
import dagger.hilt.android.lifecycle.HiltViewModel
import com.nostrvault.data.model.FeedThreadMemo
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.FlowPreview
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import javax.inject.Inject

/**
 * ViewModel for the main feed screen.
 * Bridges FeedService + NostrService state into composable-friendly flows.
 */
@OptIn(FlowPreview::class, kotlinx.coroutines.ExperimentalCoroutinesApi::class)
@HiltViewModel
class FeedViewModel @Inject constructor(
    private val feedService: FeedService,
    private val nostrService: NostrService,
    private val pendingPostManager: com.nostrvault.service.PendingPostManager,
    private val configStore: ConfigStore,
    private val notificationManager: NotificationManager,
    private val zapSendService: ZapSendService,
    private val liveFeedService: LiveFeedService,
    private val marketplaceFeedService: MarketplaceFeedService,
    private val reelsFeedService: ReelsFeedService,
    private val interestListService: com.nostrvault.service.InterestListService,
    relayImportService: com.nostrvault.service.RelayImportService,
    logStore: com.nostrvault.relay.LogStore,
    private val importJobService: com.nostrvault.service.ImportJobService,
    walletStatus: com.nostrvault.service.WalletStatus,
) : ViewModel() {

    /** Why Underrated came back empty: a follows-only web offers Build your wider network. */
    val underratedEmptyReason: StateFlow<com.nostrvault.service.UnderratedEmptyReason?> = feedService.underratedEmptyReason

    /** The Vault's wider_network job is running (ImportJobService, the same one Still to bring in runs). */
    val widerNetworkBuilding: StateFlow<Boolean> = importJobService.jobs
        .map { it?.job(com.nostrvault.service.ImportJobs.WIDER_NETWORK)?.isRunning == true }
        .distinctUntilChanged()
        .stateIn(viewModelScope, SharingStarted.Eagerly, false)

    private var widerNetworkWatch: Job? = null

    /**
     * Underrated's Build your wider network: runs the wider_network job through ImportJobService, follows it while
     * it runs, and reloads Underrated when it ends (the job swaps the wider web in).
     */
    fun buildWiderNetwork() {
        if (widerNetworkWatch?.isActive == true) return
        widerNetworkWatch = viewModelScope.launch {
            val code = importJobService.run(com.nostrvault.service.ImportJobs.WIDER_NETWORK)
            com.nostrvault.service.ImportJobs.runRefusal(code)?.let {
                notificationManager.showToast(it, com.nostrvault.ui.notification.PillTone.WARNING)
            }
            if (code != com.nostrvault.service.ImportJobs.RUN_STARTED) return@launch
            do {
                delay(3_000L)
                val running = importJobService.read()?.job(com.nostrvault.service.ImportJobs.WIDER_NETWORK)?.isRunning
            } while (running == true)
            if (_feedMode.value == FeedMode.UNDERRATED) refresh()
        }
    }

    init {
        // The relay starts the wider web by itself after setup: reload Underrated when it ends (the button's own
        // watch already does that for runs it started).
        viewModelScope.launch {
            widerWebFinished(widerNetworkBuilding).collect {
                if (_feedMode.value == FeedMode.UNDERRATED && widerNetworkWatch?.isActive != true) refresh()
            }
        }
    }

    /** The Underrated empty screen asks for the jobs list once, so a run started elsewhere shows as running. */
    fun refreshImportJobs() = importJobService.refresh()

    /** The relay is importing; an empty feed says so rather than "no notes". */
    val isRelayImporting: StateFlow<Boolean> = relayImportService.isImporting
    val relayImportStatus: StateFlow<String> = relayImportService.importStatusMessage

    /** The relay is booting: an empty Following feed says so (iOS emptyStateView). */
    val isRelayBooting: StateFlow<Boolean> = com.nostrvault.relay.RelayForegroundService.relayStatus
        .map { it == com.nostrvault.relay.RelayForegroundService.RelayStatus.BOOTING }
        .distinctUntilChanged()
        .stateIn(
            viewModelScope,
            SharingStarted.WhileSubscribed(5000),
            // The real value from the first frame, so a cold launch never
            // flashes "No Following Feed" before "Relay Starting...".
            com.nostrvault.relay.RelayForegroundService.relayStatus.value ==
                com.nostrvault.relay.RelayForegroundService.RelayStatus.BOOTING,
        )
    val relayBootStatus: StateFlow<String> = logStore.bootStatusMessage

    private companion object {
        /** Relays answer metadata in bursts; three UI passes a second is plenty. */
        const val PROFILE_SAMPLE_MS = 300L
    }

    /** The active account's hex pubkey; tutorial progress is saved under it. */
    val activeHexPubkey: StateFlow<String> = configStore.config
        .map { nostrService.activeHexPubkey }
        .distinctUntilChanged()
        .stateIn(viewModelScope, SharingStarted.Eagerly, nostrService.activeHexPubkey)

    /**
     * Live streams come from their own service rather than the note list: a
     * kind-30311 event is a replaceable announcement, and one that ended two
     * minutes ago still says "live" in anything cached, so Live always
     * refetches on entry.
     */
    val liveStreams = liveFeedService.streams
    val liveLoading = liveFeedService.isLoading
    /** No relay answered the last Live load: "Could not reach any relay". */
    val liveLoadFailed = liveFeedService.loadFailed
    /** Following, and the account follows nobody: nothing was asked. */
    val liveFollowSetIsEmpty = liveFeedService.followSetIsEmpty
    /** Who Live's Global side let in on the last load. */
    val liveGlobalGate = liveFeedService.globalGate

    fun refreshLive() = liveFeedService.refresh()

    val marketListings = marketplaceFeedService.listings
    val marketLoading = marketplaceFeedService.isLoading
    val marketCategory = marketplaceFeedService.selectedCategory
    val marketScope = marketplaceFeedService.listingScope
    val marketFollowSetIsEmpty = marketplaceFeedService.followSetIsEmpty
    val marketLoadFailed = marketplaceFeedService.loadFailed
    fun setMarketScope(scope: com.nostrvault.data.model.ReelsScope) = marketplaceFeedService.setScope(scope)
    /** Marketplace asked for Global: the global warning is up. */
    val marketGlobalWarning = marketplaceFeedService.globalWarningPending
    fun confirmMarketGlobal() = marketplaceFeedService.confirmGlobal()
    fun cancelMarketGlobal() = marketplaceFeedService.cancelGlobal()
    fun refreshMarketplace() = marketplaceFeedService.refresh()
    fun loadMarketplaceIfNeeded() = marketplaceFeedService.loadIfNeeded()
    fun selectMarketCategory(category: com.nostrvault.data.model.MarketCategory?) =
        marketplaceFeedService.selectCategory(category)

    fun liveStream(address: String) = liveFeedService.streams.value.firstOrNull { it.address == address }

    // ── Reels ────────────────────────────────────────────────────
    //
    // Like Live, Reels has its own service and its own relay queries; the note
    // subscription idles while it is showing (see FeedService.switchMode).

    val reels: StateFlow<List<Reel>> = reelsFeedService.reels
    val reelsLoading: StateFlow<Boolean> = reelsFeedService.isLoading
    val reelsLoadingMore: StateFlow<Boolean> = reelsFeedService.isLoadingMore
    val reelsLoadFailed: StateFlow<Boolean> = reelsFeedService.loadFailed
    val reelsFollowSetIsEmpty: StateFlow<Boolean> = reelsFeedService.followSetIsEmpty
    val reelsScope: StateFlow<ReelsScope> = reelsFeedService.reelsScope
    val reelsMuted: StateFlow<Boolean> = reelsFeedService.isMuted
    val reelsClassic: StateFlow<Boolean> = reelsFeedService.classic
    val reelsClassicSearch: StateFlow<String> = reelsFeedService.classicSearch
    val isLoadingContacts: StateFlow<Boolean> = feedService.isLoadingContacts
    /** A contact load has finished for this account: what "you follow nobody" needs behind it. */
    val hasAttemptedContactLoad: StateFlow<Boolean> = feedService.hasAttemptedContactLoad
    val isLoadingFeed: StateFlow<Boolean> = feedService.isLoadingFeed
    val isLoadingPopular: StateFlow<Boolean> = feedService.isLoadingPopular

    /** Rank and score for the 🔥 line over each Popular post, by note id; empty elsewhere. */
    val popularRanks: StateFlow<Map<String, PopularRank>> = combine(
        feedService.feedMode, feedService.filteredNotes, feedService.popularNoteScores, feedService.showPopularEngagement,
    ) { mode, notes, scores, shown ->
        if (mode != FeedMode.POPULAR || !shown || scores.isEmpty()) return@combine emptyMap()
        FeedFilterEngine.popularRanks(notes.map { it.id }, scores)
            .mapValues { (id, rank) -> PopularRank(rank, scores.getValue(id)) }
    }.stateIn(viewModelScope, SharingStarted.Eagerly, emptyMap())

    fun loadReelsIfNeeded() = reelsFeedService.loadIfNeeded()
    fun refreshReels() = reelsFeedService.refresh()
    fun loadMoreReels() = reelsFeedService.loadMore()
    fun didShowReel(id: String) = reelsFeedService.didShow(id)
    fun pruneBlockedReels() = reelsFeedService.pruneBlocked()
    fun setReelsScope(scope: ReelsScope) = reelsFeedService.setScope(scope)
    fun setReelsMuted(muted: Boolean) = reelsFeedService.setMuted(muted)
    fun setReelsClassic(on: Boolean) = reelsFeedService.setClassic(on)
    fun searchClassicReels(query: String) = reelsFeedService.setClassicSearch(query)
    fun fetchMissingProfiles(pubkeys: List<String>) = nostrService.fetchMissingProfiles(pubkeys)

    /**
     * Reels are not in the feed's note list, so the compose and thread screens
     * (which resolve their target through FeedService.findNote) would not find
     * one. Registering it first is what NoteDetail and Profile already do.
     */
    fun cacheNote(note: FeedNote) = feedService.cacheNote(note)

    // Zap result feedback for the UI (toast)

    // ── Feed state ───────────────────────────────────────────────

    val notes: StateFlow<List<FeedNote>> = feedService.notes

    /**
     * Anything in the note list at all, before the mode's filter: the feed's
     * loading and empty screens give way to it (iOS reads `feedService.notes`).
     */
    val hasNotes: StateFlow<Boolean> = feedService.notes
        .map { it.isNotEmpty() }
        .distinctUntilChanged()
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), feedService.notes.value.isNotEmpty())

    /**
     * The feed's relays are all up and not one has connected: Recipes, which
     * only relays answer, says so. Paused or disconnected is not a failure.
     */
    val feedRelaysUnreachable: StateFlow<Boolean> = feedService.connectionStatus
        .map { it == "Connecting..." }
        .distinctUntilChanged()
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), false)

    /**
     * Profiles as Compose state rather than a `StateFlow` the screen collects.
     *
     * This alone is not the win — `SnapshotStateMap` has one state record, so
     * any write invalidates every scope that read the map, exactly like a new
     * `Map` instance would. What it buys is *where* the read happens: the
     * screen no longer holds a `collectAsState` at the top of the composition,
     * so each feed row can wrap its own lookups in `derivedStateOf` and be
     * invalidated only when the profiles that row actually shows change. See
     * `FeedScreen`'s per-row `cardProfiles`.
     *
     * Still sampled, because the relay answers a metadata batch in bursts and
     * three UI passes a second is plenty for a name appearing.
     */
    val profileState: SnapshotStateMap<String, FeedProfile> =
        mutableStateMapOf<String, FeedProfile>().apply { putAll(nostrService.profiles.value) }
    val noteStats: StateFlow<Map<String, NoteStats>> = feedService.noteStats
    val likedEventIds: StateFlow<Set<String>> = feedService.likedEventIds
    val zappedEventIds: StateFlow<Map<String, Int>> = feedService.zappedEventIds
    val repostedEventIds: StateFlow<Set<String>> = feedService.repostedEventIds
    val connectionStatus: StateFlow<String> = feedService.connectionStatus

    /// Discovery's empty state needs both of these to say *why* it is empty:
    /// still building, nobody followed, or relays that returned nothing.
    val isLoadingExtendedNetwork: StateFlow<Boolean> = feedService.isLoadingExtendedNetwork
    /** Discover's tally found people: an empty Discover then isn't the relays' fault. */
    val extendedNetworkFound: StateFlow<Boolean> = feedService.extendedNetworkPubkeys
        .map { it.isNotEmpty() }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), feedService.extendedNetworkPubkeys.value.isNotEmpty())
    val followedPubkeys: StateFlow<List<String>> = feedService.followedPubkeys

    // ── Pending notes (new posts indicator) ────────────────────
    // Counted through the current feed's filter, not raw: Global with the Web
    // of Trust on drops most of what arrives, and a raw count put a "new posts"
    // pill over nothing. Re-counted when the filter's inputs change (they all
    // end in a new filtered list or a config change).
    val pendingNoteCount: StateFlow<Int> = combine(
        feedService.pendingNotes,
        feedService.filteredNotes,
        feedService.filteredMediaNotes,
        configStore.config,
    ) { pending, _, _, _ -> feedService.visiblePendingCount(pending) }
        .distinctUntilChanged()
        .flowOn(Dispatchers.Default)
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), 0)

    fun applyPendingNotes() {
        feedService.applyPendingNotes()
    }

    init {
        // Starts, or quietly finishes, Fill your vault once the follow list is known.
        com.nostrvault.vaultguide.FillYourVaultCoordinator.start(feedService, interestListService, activeHexPubkey)
    }

    init {
        // Diff the profile map off the main thread and write only what changed:
        // the cache holds up to 5,000 entries, and scanning that on the main
        // thread three times a second would cost more than the recompositions
        // this is here to avoid.
        viewModelScope.launch(Dispatchers.Default) {
            nostrService.profiles.sample(PROFILE_SAMPLE_MS).collect { snapshot ->
                val changed = snapshot.filterTo(HashMap()) { (pubkey, profile) ->
                    profileState[pubkey] != profile
                }
                // Entries only disappear when the service trims its cache.
                val dropped = if (snapshot.size < profileState.size) {
                    profileState.keys.filterTo(ArrayList()) { it !in snapshot }
                } else {
                    emptyList()
                }
                if (changed.isEmpty() && dropped.isEmpty()) return@collect
                withContext(Dispatchers.Main) {
                    profileState.putAll(changed)
                    dropped.forEach { profileState.remove(it) }
                }
            }
        }

        // The cached feed is a local read: show it now, as the iPhone does,
        // rather than an empty feed until the relay is up.
        feedService.prewarmFromCache()

        // Staggered startup: wait for relay to be ready before loading feed
        // to avoid OOM from relay + feed + media all starting simultaneously.
        viewModelScope.launch {
            com.nostrvault.relay.RelayForegroundService.readyForConnections.collect { ready ->
                if (ready && feedService.needsInitialLoad()) {
                    feedService.startInitialLoad()
                    return@collect
                }
            }
        }
    }

    // Starts from the service's mode, not a second read of defaultFeedMode.
    // The service is a singleton built before setup runs, so on a fresh
    // install the two reads disagreed: the tab said what setup chose while
    // the service loaded the default, and picking that tab again did nothing.
    private val _feedMode = MutableStateFlow(feedService.feedMode.value)
    val feedMode: StateFlow<FeedMode> = _feedMode.asStateFlow()

    private val _isRefreshing = MutableStateFlow(false)
    val isRefreshing: StateFlow<Boolean> = _isRefreshing.asStateFlow()

    // The service's own in-flight flag. This was a local flag set true and
    // false around a non-suspending call, so it was never true long enough for
    // the spinner to show.
    val isLoadingMore: StateFlow<Boolean> = feedService.loadingOlder

    // ── Filtered notes ───────────────────────────────────────────
    // Use FeedService.filteredNotes which is already filtered by FeedFilterEngine
    // (handles follow list, WoT, blocked users, mode-specific rules, reply stripping)

    val filteredNotes: StateFlow<List<FeedNote>> = feedService.filteredNotes

    // Media-only notes for the grid (FeedMode.MEDIA). Already filtered by
    // FeedFilterEngine.filterMediaNotes (media-bearing, blocked/WoT rules).
    val mediaNotes: StateFlow<List<FeedNote>> = feedService.filteredMediaNotes

    // ── Feed layout mode (expanded / threaded) ──────────

    private val _layoutModeToggle = MutableStateFlow(0) // bump to trigger recomputation

    /**
     * Threading only makes sense on a timeline of notes; a media grid or an
     * article list has no replies to gather. Mirrors iOS
     * `FeedView.currentFeedSupportsThreading`.
     */
    /** Whether [mode] can switch to Threaded View; the rest have no layout button. */
    fun feedSupportsThreading(mode: FeedMode): Boolean = when (mode) {
        FeedMode.FOLLOWING, FeedMode.DISCOVERY, FeedMode.GLOBAL, FeedMode.POPULAR,
        FeedMode.CATCH_UP, FeedMode.UNDERRATED, FeedMode.HASHTAGS -> true
        FeedMode.MEDIA, FeedMode.ARTICLES, FeedMode.RECIPES, FeedMode.POLLS, FeedMode.LIVE, FeedMode.MARKETPLACE, FeedMode.REELS, FeedMode.MUSIC, FeedMode.RELAYS, FeedMode.BY_PERSON -> false
    }

    /**
     * The stored layout for the current feed; anything else, including the
     * retired Compact View, reads as expanded. Mirrors iOS
     * `FeedView.layoutModeForCurrentFeed`.
     */
    val layoutMode: StateFlow<FeedLayoutMode> = combine(
        _feedMode,
        _layoutModeToggle,
        configStore.config,
    ) { mode, _, config -> resolveLayoutMode(mode, config) }
        // Starts as the stored layout, so the first frame draws the feed in it.
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), resolveLayoutMode(_feedMode.value, configStore.config.value))

    private fun resolveLayoutMode(mode: FeedMode, config: com.nostrvault.relay.HavenConfig): FeedLayoutMode =
        FeedLayoutMode.resolve(config.feedLayoutModes[mode.name]).clamped(supportsThreading = feedSupportsThreading(mode))

    /** Whole conversations instead of loose rows. */
    val threadedModeEnabled: StateFlow<Boolean> = layoutMode
        .map { it == FeedLayoutMode.THREADED }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), layoutMode.value == FeedLayoutMode.THREADED)

    /**
     * Toggle the current feed between expanded and threaded and persist it.
     * Returns what changed, for the pill the button leaves ([feedLayoutNote]),
     * or null when the layout stayed put.
     */
    fun cycleLayoutMode(): FeedLayoutSwitch? {
        val mode = _feedMode.value
        return setLayoutMode(layoutMode.value.next(supportsThreading = feedSupportsThreading(mode)))
    }

    /** Jump straight to a layout. Returns what changed, or null when nothing did. */
    fun setLayoutMode(mode: FeedLayoutMode): FeedLayoutSwitch? {
        val feedMode = _feedMode.value
        val resolved = mode.clamped(supportsThreading = feedSupportsThreading(feedMode))
        val previous = resolveLayoutMode(feedMode, configStore.config.value)
        configStore.update { config ->
            config.copy(
                feedLayoutModes = config.feedLayoutModes + (feedMode.name to resolved.storageKey),
            )
        }
        // Expanded starts with replies off (single posts), threaded with them
        // on (whole conversations); the Replies filter still flips them by
        // hand in either layout (Logen, 2026-11-11). Only a real switch
        // moves it, and only on feeds whose layout can change.
        // Hashtags runs its own subscription; the Replies filter is not its.
        val movesReplies = resolved != previous && feedMode != FeedMode.HASHTAGS &&
            feedService.showReplies.value != resolved.showsRepliesByDefault
        if (movesReplies) feedService.setShowReplies(resolved.showsRepliesByDefault)
        _layoutModeToggle.value++
        resortThreads()
        if (resolved == previous) return null
        return FeedLayoutSwitch(resolved, repliesShown = resolved.showsRepliesByDefault.takeIf { movesReplies })
    }

    /**
     * The current feed's notes grouped into conversations. Empty outside
     * threaded mode. Mirrors iOS `FeedView.feedThreads`.
     */
    /**
     * Which of the ancestors this feed is missing have actually been fetched.
     *
     * The grouping is built from the note list plus whatever `findNote` could
     * resolve *at that moment*, so a root that arrives afterwards changes
     * nothing until the note list itself changes — which on a quiet feed left
     * a thread card stuck on "Loading the start of this thread..." with the
     * root already sitting in the cache. Regrouping on this, rather than on
     * the whole cache, keeps quoted notes and repost originals (which arrive
     * constantly and change no thread) from regrouping the timeline.
     */
    private val resolvedAncestorIds: Flow<Set<String>> = threadedModeEnabled.flatMapLatest { threaded ->
        // Only Threaded View groups; the other layouts never read this.
        if (!threaded) return@flatMapLatest flowOf(emptySet())
        combine(
            // The gaps once per note list, not again for every parent fetched.
            filteredNotes.map { FeedAncestorBatch.gaps(it) },
            feedService.parentNotesCache,
        ) { gaps, cache -> FeedAncestorBatch.resolved(gaps, cache) }
            .distinctUntilChanged()
            // Parents arrive one by one while scrolling: one regroup per window.
            .batched(FeedAncestorBatch.WINDOW_MS)
    }.distinctUntilChanged()
        .flowOn(Dispatchers.Default)

    /** The threads the last grouping built, so a regroup lays out only the changed ones. */
    private val threadMemo = FeedThreadMemo()

    /**
     * The viewer's blocks, as hex pubkeys, for surfaces that have to filter
     * themselves rather than ride the feed pipeline (the Music feed reads
     * Wavlake, not the relay).
     */
    val blockedPubkeys: StateFlow<Set<String>> = configStore.config
        .map { feedService.blockedHexForActiveAccount() }
        .distinctUntilChanged()
        .stateIn(viewModelScope, SharingStarted.Eagerly, feedService.blockedHexForActiveAccount())

    /** Holds thread cards where they are on screen until [resortThreads] (FeedThreadOrderFreeze). */
    private val threadOrder = FeedThreadOrderFreeze()
    private val threadResorts = MutableStateFlow(0)

    /** The pill, pull to refresh, the Feed tab, a feed/layout/account switch and returning to the app. */
    fun resortThreads() {
        threadOrder.resort()
        threadResorts.value++
    }

    // Every return to the app sorts afresh (the process, not this screen:
    // coming back from a note you replied in must not move its card), and so
    // does another account's feed.
    private val resortOnAppStart = object : androidx.lifecycle.DefaultLifecycleObserver {
        override fun onStart(owner: androidx.lifecycle.LifecycleOwner) = resortThreads()
    }

    init {
        androidx.lifecycle.ProcessLifecycleOwner.get().lifecycle.addObserver(resortOnAppStart)
        viewModelScope.launch { activeHexPubkey.drop(1).collect { resortThreads() } }
    }

    override fun onCleared() {
        androidx.lifecycle.ProcessLifecycleOwner.get().lifecycle.removeObserver(resortOnAppStart)
        super.onCleared()
    }

    val feedThreads: StateFlow<List<FeedThread>> = combine(
        filteredNotes,
        threadedModeEnabled,
        resolvedAncestorIds,
        // Blocking or muting can hide a thread's root or an ancestor without
        // changing the visible note list, so regroup on them directly.
        configStore.config.map { it.blockedForActiveAccount() to it.mutedFor(it.activeOrOwnerNpub()) }.distinctUntilChanged(),
        // A resort() bump re-runs this with the frozen order dropped.
        feedService.feedThreadReplies.combine(threadResorts) { replies, _ -> replies },
    ) { notes, threaded, _, _, fetchedReplies -> buildFeedThreads(notes, threaded, fetchedReplies) }
        .flowOn(Dispatchers.Default)
        // A launch that restored the saved feed draws its threads in the first frame.
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), initialFeedThreads())

    /**
     * The threads for the cached feed the screen opens on, built here on
     * main so the first frame has them; the flow above takes over from its
     * first emission. Global and Popular fetch their replies first, so they
     * start empty, as before.
     */
    private fun initialFeedThreads(): List<FeedThread> {
        val notes = feedService.filteredNotes.value
        if (notes.isEmpty() || !threadedModeEnabled.value) return emptyList()
        if (FeedThreadReplies.fetchesReplies(feedService.feedMode.value)) return emptyList()
        return buildFeedThreads(notes, threaded = true, fetchedReplies = emptyMap())
    }

    private fun buildFeedThreads(
        notes: List<FeedNote>,
        threaded: Boolean,
        fetchedReplies: Map<String, FeedNote>,
    ): List<FeedThread> =
        // Hashtags groups its own sections (HashtagsFeed).
        if (!threaded || _feedMode.value == FeedMode.HASHTAGS) emptyList<FeedThread>().also { threadOrder.resort() } else {
            val blocked = feedService.blockedHexForActiveAccount()
            val mutes = feedService.feedMuteCheck()
            // Popular holds only top-level posts, and Global's stream rarely
            // carries the replies to what it shows, so their replies are
            // fetched separately for this view, and the feed's own order is
            // kept: a reply landing later doesn't reshuffle the posts.
            val fetchesReplies = FeedThreadReplies.fetchesReplies(feedService.feedMode.value)
            if (fetchesReplies) feedService.loadFeedThreadReplies(notes.map { it.id })
            val pool = if (fetchesReplies) {
                // Fetched replies skip the feed filter: a muted one goes here.
                FeedThreadReplies.attach(notes, fetchedReplies.values.filterNot(mutes::hides), blocked)
            } else {
                notes
            }
            val threads = FeedThreadGrouping.withoutBlocked(
                FeedThreadGrouping.build(pool, keepFeedOrder = fetchesReplies, memo = threadMemo) { id ->
                    // A blocked author's or muted post is never pulled in as context.
                    feedService.findNote(id)?.takeIf { it.pubkey !in blocked && !mutes.hides(it) }
                },
                blocked,
                mutes::hides,
            ) { id -> feedService.findNote(id) }
            // Popular and Global already keep the feed's order.
            if (fetchesReplies) threads else threadOrder.apply(threads)
        }

    fun fetchMissingNote(id: String) = feedService.fetchMissingNote(id)

    /** Retry from "Could not load original note": asks again even if just given up on. */
    fun retryMissingNote(id: String) = feedService.retryMissingNote(id)

    // ── Feed filter toggles (per-mode) ─────────────────────────

    /** Persisted, and the same value as Settings' "Auto-Load New Posts". */
    val autoLoadEnabled: StateFlow<Boolean> = configStore.config
        .map { it.autoLoadNewPosts }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), configStore.config.value.autoLoadNewPosts)

    /** Appearance's "New Posts Pill"; off, pull-to-refresh takes in waiting posts. */
    val showNewPostsPill: StateFlow<Boolean> = configStore.config
        .map { it.showNewPostsPill }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), configStore.config.value.showNewPostsPill)

    val showReposts: StateFlow<Boolean> = feedService.showReposts

    val showReplies: StateFlow<Boolean> = feedService.showReplies

    // Derived from FeedService's media sub-mode so the toggle reflects (and drives)
    // the actual subscription/filter scope rather than a disconnected local flag.
    val mediaFollowingOnly: StateFlow<Boolean> = feedService.mediaFeedMode
        .map { it == MediaFeedMode.FOLLOWING }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), true)

    val popularFilter: StateFlow<PopularFilter> = feedService.popularFilter

    /** Global (and Media's Global) shows everyone rather than your Web of Trust. */
    val globalShowsEveryone: StateFlow<Boolean> = configStore.config
        .map { it.globalShowsEveryone }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), configStore.config.value.globalShowsEveryone)

    /** Languages Global is narrowed to; empty is every language. */
    val globalFeedLanguages: StateFlow<List<String>> = configStore.config
        .map { it.globalFeedLanguages }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), configStore.config.value.globalFeedLanguages)

    /** Global filters against this graph; empty means the relay hasn't built it yet. */
    val trustGraphReady: StateFlow<Boolean> = feedService.wotPubkeys
        .map { it.isNotEmpty() }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), feedService.wotPubkeys.value.isNotEmpty())

    /** The graph is built and empty: this account follows nobody yet. */
    val noWebOfTrustYet: StateFlow<Boolean> = combine(feedService.wotCacheRead, feedService.wotPubkeys) { read, wot ->
        read && wot.isEmpty()
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), feedService.hasNoWebOfTrustYet())

    // Declared after _feedMode, which the reload reads.
    init {
        reloadOnTrustScopeChange()
        followServiceMode()
    }

    /** The shield is one app-wide setting; [reloadOnTrustScopeChange] follows every flip. */
    fun setGlobalShowsEveryone(on: Boolean) {
        feedService.setGlobalShowsEveryone(on)
    }

    /**
     * The note feeds re-filter and reload inside FeedService; feeds with their
     * own service refetch under the new scope. Watches the setting rather than
     * the button, so a flip from a hashtag screen reloads this feed too.
     */
    private fun reloadOnTrustScopeChange() {
        viewModelScope.launch {
            configStore.config.map { it.globalShowsEveryone }.distinctUntilChanged().drop(1).collect {
                when (_feedMode.value) {
                    FeedMode.REELS -> reelsFeedService.refresh()
                    FeedMode.LIVE -> liveFeedService.refresh()
                    FeedMode.MARKETPLACE -> marketplaceFeedService.refresh()
                    else -> Unit
                }
            }
        }
    }

    val articlesScope = feedService.articlesFeedMode
    val recipesScope = feedService.recipesFeedMode
    val pollsScope = feedService.pollsFeedMode
    val pollStatus = feedService.pollStatusFilter

    fun setPollStatus(filter: com.nostrvault.data.model.PollStatusFilter) = feedService.setPollStatusFilter(filter)
    val liveScope = liveFeedService.liveScope

    /**
     * Following or Global for the given feed. Global starts on the Web of
     * Trust, so no warning here; only the shield's Everyone has one.
     */
    fun setScope(mode: FeedMode, global: Boolean) {
        val reels = if (global) ReelsScope.GLOBAL else ReelsScope.FOLLOWING
        val media = if (global) MediaFeedMode.GLOBAL else MediaFeedMode.FOLLOWING
        when (mode) {
            FeedMode.MEDIA -> feedService.setMediaFeedMode(media)
            FeedMode.ARTICLES, FeedMode.RECIPES, FeedMode.POLLS -> feedService.setLongFormFeedMode(mode, media)
            FeedMode.REELS -> reelsFeedService.setScope(reels)
            FeedMode.LIVE -> liveFeedService.setScope(reels)
            FeedMode.MARKETPLACE -> marketplaceFeedService.setScope(reels)
            else -> Unit
        }
    }
    fun setGlobalFeedLanguages(codes: List<String>) = feedService.setGlobalFeedLanguages(codes)

    // The service's flag, which the rank line reads: a second copy here left the Ranks button inert.
    val showEngagementStats: StateFlow<Boolean> = feedService.showPopularEngagement

    fun toggleAutoLoad() { configStore.update { it.copy(autoLoadNewPosts = !it.autoLoadNewPosts) } }
    fun toggleShowReposts() { feedService.setShowReposts(!showReposts.value) }
    fun toggleShowReplies() { feedService.setShowReplies(!showReplies.value) }
    fun toggleShowEngagementStats() { feedService.toggleShowPopularEngagement() }
    fun setPopularFilter(filter: PopularFilter) { feedService.setPopularFilter(filter) }

    // ── Actions ──────────────────────────────────────────────────

    /**
     * The service holds the feed mode; this screen follows it. The Dashboard,
     * the Live tile and the Fill-your-vault guide switch the service directly,
     * and the screen used to read it once and stay on the old feed.
     */
    private fun followServiceMode() {
        viewModelScope.launch {
            feedService.feedMode.collect { mode ->
                if (mode != _feedMode.value) showFeed(mode)
            }
        }
    }

    fun setFeedMode(mode: FeedMode) {
        showFeed(mode)
        // A no-op when the service is already there (a switch it announced).
        feedService.switchFeedMode(mode)
    }

    /** Points the screen at [mode] and wakes the service that feeds it. */
    private fun showFeed(mode: FeedMode) {
        val previous = _feedMode.value
        _feedMode.value = mode
        resortThreads()
        if (previous == FeedMode.REELS && mode != FeedMode.REELS) {
            // A page still in flight has no one left to show it to.
            reelsFeedService.disconnect()
        }
        if (mode == FeedMode.REELS) {
            // No list scrolls in Reels, so nothing would ever un-condense a
            // bottom bar condensed by the last feed; the page chrome is laid
            // out against the full bar.
            com.nostrvault.ui.components.ScrollChrome.reset()
            reelsFeedService.loadIfNeeded()
        }
        // Live and Marketplace load from their own services. Music (Wavlake)
        // and Hashtags (HashtagsFeedViewModel's #t REQ) need nothing here;
        // the service idles the note timeline for all of them.
        if (mode == FeedMode.MARKETPLACE) marketplaceFeedService.loadIfNeeded()
        if (mode == FeedMode.LIVE) liveFeedService.refresh()
    }

    fun refresh() {
        // Ask the embedded relay to catch up its inbox/outbox from external
        // relays too, so a feed pull-to-refresh also freshens the Dashboard,
        // DMs, and notifications. Non-blocking, coalesced in Go, safe when the
        // relay isn't running.
        runCatching { com.nostrvault.relay.HavenBridge.requestRelaySync() }
        // Feeds with their own service refresh it; the note timeline has no
        // REQ for them, so its refresh would hold the spinner to the timeout.
        when (_feedMode.value) {
            FeedMode.REELS -> { reelsFeedService.refresh(); return }
            FeedMode.LIVE -> { liveFeedService.refresh(); return }
            FeedMode.MARKETPLACE -> { marketplaceFeedService.refresh(); return }
            FeedMode.MUSIC, FeedMode.HASHTAGS, FeedMode.RELAYS, FeedMode.BY_PERSON -> return
            else -> Unit
        }
        // Refreshing takes in the posts waiting behind the New Posts pill, the
        // only way to reach them with the pill switched off (iOS #276).
        feedService.applyPendingNotes()
        resortThreads()
        viewModelScope.launch {
            _isRefreshing.value = true
            feedService.refresh()
            _isRefreshing.value = false
        }
    }

    fun loadMore() = feedService.loadOlderNotes()

    /** Underrated has another page of its list to show (its end-of-list footer waits for the last). */
    fun dvmHasMore(): Boolean = feedService.dvmHasMore()

    /** Underrated's 10-minute refresh while on screen: no pull spinner, the list stays up. */
    fun refreshLocalDvmFeed() = feedService.refreshLocalDvmFeed()

    /** Tap ([emoji] null) toggles the reaction; a picked emoji is sent or, if already sent, taken back. */
    fun likeNote(noteId: String, emoji: String? = null) = feedService.likeNote(noteId, emoji)

    /** After the send-delay countdown, so the banner can undo it. */
    fun repostNote(noteId: String) = pendingPostManager.startRepost(noteId, feedService)

    /** Feed videos play inline, muted, while on screen (Settings > Advanced > Autoplay Videos). */
    val autoplayVideos: StateFlow<Boolean> = configStore.config
        .map { it.autoplayVideos }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), configStore.config.value.autoplayVideos)

    /** The bolt only shows when a zap can be sent: a wallet (NWC or Cashu), zap buttons on, a signer. */
    val canZap: StateFlow<Boolean> = walletStatus.state
        .map { it.canZap }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), walletStatus.current().canZap)

    /** One tap on the bolt: the default amount from Wallet settings (never under 1 sat), no sheet. */
    fun quickZap(noteId: String) = zapNote(noteId, com.nostrvault.ui.components.quickZapSats(configStore.config.value.defaultZapAmount))

    fun zapNote(noteId: String, amount: Int = 21, comment: String = "") {
        viewModelScope.launch {
            val note = feedService.findNote(noteId)
            if (note == null) {
                notificationManager.showError("Note not found")
                return@launch
            }
            // Real NIP-57 zap; effective id redirects kind-6 reposts to the
            // reposted event. ZapSendService bumps local stats on success.
            // The zap pill reports it (docs/pills.md).
            notificationManager.zapping(zapRecipientName(nostrService.profiles.value, note.effectiveAuthor), amount) {
                zapSendService.zapNote(note.effectiveEventId, note.effectiveAuthor, amount, message = comment)
            }.onSuccess { ZapFlight.launch(note.effectiveEventId) }
        }
    }

    /** After the send-delay countdown, so the banner can undo it. */
    fun deleteNote(noteId: String) = pendingPostManager.startDelete(noteId, nostrService, feedService)

    fun isOwnNote(pubkey: String): Boolean {
        return pubkey == nostrService.activeHexPubkey
    }

    // ── Moderation ─────────────────────────────────────────────
    //
    // Same paths NoteDetailScreen already uses. Blocking writes the npub to
    // `blockedNpubs`, publishes the mute list, and drops the author's notes from
    // the in-memory feed — which is why the feed visibly loses them without a
    // reload. Block and mute are one action in this app; the menu says "Block"
    // once rather than offering two labels for the same event.

    fun blockUser(pubkey: String) {
        viewModelScope.launch { feedService.blockUser(pubkey) }
    }

    // Avatar quick menu (iOS FeedView avatar toolbar).
    fun isFollowing(pubkey: String): Boolean = feedService.isFollowing(pubkey)

    // ── Fill your feed ────────────────────────────────────────────

    /** Follow or unfollow from the guide's profile card. FeedService shows the banner. */
    fun toggleFollowFromGuide(pubkey: String) {
        // A guide follow always counts: kept, never rolled back (KeptFollow).
        if (feedService.isFollowing(pubkey)) feedService.unfollowUser(pubkey) else feedService.followUser(pubkey, keep = true)
    }

    fun unfollowFromGuide(pubkey: String) {
        feedService.unfollowUser(pubkey)
    }

    /**
     * The small profile card's data, from the sources the profile page uses:
     * notes already on screen first, then the newest 3 from the relays, and
     * the person's follow list for the count. Never blocks Follow.
     */
    suspend fun loadProfileCard(pubkey: String): com.nostrvault.vaultguide.ProfileCardData {
        if (nostrService.profiles.value[pubkey] == null) nostrService.fetchMissingProfiles(listOf(pubkey))
        val config = configStore.config.value
        val relays = buildList {
            config.nostrURL?.let { add(it) }
            addAll(config.activeFeedRelays.take(3))
            addAll(nostrService.outboxRelays.value[pubkey].orEmpty().take(3))
        }.distinct()
        val filter = kotlinx.serialization.json.buildJsonObject {
            put("kinds", kotlinx.serialization.json.JsonArray(listOf(kotlinx.serialization.json.JsonPrimitive(1))))
            put("authors", kotlinx.serialization.json.JsonArray(listOf(kotlinx.serialization.json.JsonPrimitive(pubkey))))
            put("limit", kotlinx.serialization.json.JsonPrimitive(3))
        }.toString()
        val fetched = runCatching { nostrService.queryRawEvents(listOf(filter), relays, 6_000L) }.getOrDefault(emptyList())
            .mapNotNull { e ->
                val author = (e["pubkey"] as? kotlinx.serialization.json.JsonPrimitive)?.content
                val content = (e["content"] as? kotlinx.serialization.json.JsonPrimitive)?.content
                val at = (e["created_at"] as? kotlinx.serialization.json.JsonPrimitive)?.content?.toLongOrNull()
                if (author == pubkey && content != null && at != null) content to at else null
            }
        val shown = feedService.notes.value.filter { it.pubkey == pubkey && it.kind == 1 }
            .map { it.content to it.createdAt.time / 1000 }
        val posts = (fetched.ifEmpty { shown }).sortedByDescending { it.second }.distinct().take(3)
        val following = runCatching { nostrService.fetchNewestReplaceable(3, pubkey, emptyList()) }.getOrNull()
            ?.tags?.count { it.size >= 2 && it[0] == "p" && it[1] != pubkey }
        return com.nostrvault.vaultguide.ProfileCardData(followingCount = following, posts = posts, loadingPosts = false)
    }
    fun followUser(pubkey: String) { viewModelScope.launch { feedService.followUser(pubkey) } }
    fun unfollowUser(pubkey: String) { viewModelScope.launch { feedService.unfollowUser(pubkey) } }

    /** NIP-56 report. Also blocks the author, matching NoteDetail and iOS. */
    fun reportNote(noteId: String, pubkey: String, reason: String, description: String = "") {
        viewModelScope.launch {
            nostrService.reportEvent(noteId, pubkey, reason, description.ifBlank { null })
            feedService.blockUser(pubkey)
        }
    }

    // Exposed for BroadcastSheet which needs direct service access
    val feedServiceRef: FeedService get() = feedService
    val nostrServiceRef: NostrService get() = nostrService

    /** An artist's npub (from Wavlake) as hex, to open their profile. */
    fun npubToHex(npub: String): String? = nostrService.npubToHex(npub)
    val configStoreRef: ConfigStore get() = configStore

    // ── Scroll position persistence ────────────────────────────

    val restoredScrollPosition: StateFlow<ScrollPosition?> = feedService.restoredScrollPosition
    val scrollToTopRequest = feedService.scrollToTopRequest

    fun saveScrollPosition(index: Int, offset: Int) {
        feedService.updateScrollPosition(index, offset)
    }

    fun setFeedScrolling(active: Boolean) {
        feedService.setFeedScrolling(active)
    }

    fun clearRestoredPosition() {
        feedService.clearRestoredScrollPosition()
    }

    // ── Parent note cache (for inline reply previews) ──────────

    val parentNotesCache: StateFlow<Map<String, FeedNote>> = feedService.parentNotesCache
    val unavailableNoteIds: StateFlow<Set<String>> = feedService.unavailableNoteIds

    /** Fetched quoted events, keyed by the lookup key `quotedEventIds` holds. */
    val quotedNotesCache: StateFlow<Map<String, FeedNote>> = feedService.quotedNotes
    val parentIsNextNote: StateFlow<Set<String>> = feedService.parentIsNextNote

    fun parentNoteFor(eventId: String): FeedNote? = parentNotesCache.value[eventId]

    fun isParentNext(noteId: String): Boolean = parentIsNextNote.value.contains(noteId)

    fun fetchMissingParentNote(parentEventId: String) {
        feedService.fetchMissingNote(parentEventId)
    }

    /** Off Main: the parent lookup that follows reads this index. */
    fun warmNoteIndex() = feedService.warmNoteIndex()

    fun fetchMissingParentNotes(parentEventIds: List<String>) {
        feedService.fetchMissingNotesBatch(parentEventIds)
    }

    // ── Quoted note cache (for embedded nostr:note1/nevent1 previews) ──

    fun quotedNoteFor(identifier: String): FeedNote? = feedService.quotedNoteFor(identifier)

    fun fetchMissingQuotedNotes(identifiers: List<String>) =
        feedService.fetchMissingQuotedNotes(identifiers)

    /** The rows on screen and the next few: looked up ahead of the rest of the feed's. */
    internal fun fetchNotesNearScreen(refs: NearScreenReferences) {
        if (refs.quotes.isNotEmpty()) feedService.fetchMissingQuotedNotes(refs.quotes, nearScreen = true)
        if (refs.others.isNotEmpty()) feedService.fetchMissingNotesBatch(refs.others, nearScreen = true)
    }

    fun fetchMissingQuotedProfiles(identifiers: List<String>) =
        feedService.fetchMissingQuotedProfiles(identifiers)

    // ── Helpers ──────────────────────────────────────────────────

    // Read the live (un-sampled) map so per-note keyed lookups are never stale.
    fun profileFor(pubkey: String): FeedProfile? = nostrService.profiles.value[pubkey]
    fun statsFor(noteId: String): NoteStats? = noteStats.value[noteId]
    fun isLiked(noteId: String): Boolean = likedEventIds.value.contains(noteId)
    fun isZapped(noteId: String): Boolean = zappedEventIds.value.contains(noteId)
    fun isReposted(noteId: String): Boolean = repostedEventIds.value.contains(noteId)
}
