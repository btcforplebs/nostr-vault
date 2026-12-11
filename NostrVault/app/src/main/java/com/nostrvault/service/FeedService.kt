package com.nostrvault.service

import com.nostrvault.data.model.TrustMap
import android.content.Context
import android.os.FileObserver
import android.util.Log
import coil.ImageLoader
import coil.request.CachePolicy
import coil.request.ImageRequest
import com.nostrvault.BuildConfig
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.local.BlobNoteIndexStore
import com.nostrvault.data.local.EngagementTracker
import com.nostrvault.data.model.*
import com.nostrvault.data.remote.LookupSocketPool
import com.nostrvault.data.remote.WebSocketClient
import com.nostrvault.relay.HavenBridge
import com.nostrvault.relay.HavenConfig
import com.nostrvault.ui.notification.FollowKind
import com.nostrvault.ui.notification.NotificationManager
import com.nostrvault.ui.components.ReactionChoice
import com.nostrvault.ui.components.likedToastMessage
import com.nostrvault.util.RelayGiven
import com.nostrvault.util.ZapAmount
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.*
import java.io.File
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.locks.ReentrantLock
import dagger.hilt.android.qualifiers.ApplicationContext
import javax.inject.Inject
import javax.inject.Singleton
import kotlin.concurrent.withLock

/**
 * Feed composition service.
 * Manages feed loading, pagination, contact lists, engagement tracking,
 * filtering, and account snapshot persistence.
 *
 * Port of FeedService.swift.
 */
@Singleton
class FeedService @Inject constructor(
    @ApplicationContext internal val appContext: Context,
    internal val configStore: ConfigStore,
    internal val nostrService: NostrService,
    internal val feedFilterEngine: FeedFilterEngine,
    internal val engagementTracker: EngagementTracker,
    internal val blobNoteIndexStore: BlobNoteIndexStore,
    internal val contactManager: ContactManager,
    internal val imageLoader: ImageLoader,
    internal val notificationManager: NotificationManager,
    internal val followingBackupService: FollowingBackupService,
    internal val lookupPool: LookupSocketPool,
    internal val discoveryReach: DiscoveryReachStore,
) {
    companion object {
        /** The relay writes this into its data root (haven-go WOT_CACHE_PATH default). */
        internal const val WOT_CACHE_FILE = "wot_cache.json"
        internal const val TAG = "FeedService"
        // High bound so the user can scroll back through effectively their whole
        // history (lazy list virtualizes rendering; only a ceiling vs runaway memory).
        internal const val MAX_FEED_NOTES = 10_000
        internal const val MAX_PENDING_NOTES = 200
        internal const val MAX_RAW_EVENT_CACHE = 1000
        internal const val MAX_INJECTED_IDS = 10_000
        internal const val CONTACT_LOAD_TIMEOUT_MS = 15_000L
        // After the first kind-3 arrives, wait briefly for a newer version from
        // another relay before committing (kind-3 is replaceable → newest wins).
        internal const val CONTACT_NEWEST_GRACE_MS = 1_200L
        internal const val FEED_LOAD_TIMEOUT_MS = 20_000L
        internal const val EXTENDED_NETWORK_TIMEOUT_MS = 15_000L
        internal const val NOTE_FETCH_TIMEOUT_MS = 8_000L
        // Quoted and replied-to notes are gathered this long into one lookup, so a
        // scroll asks each relay once instead of every 300 ms.
        internal const val NOTE_FETCH_BATCH_DELAY_MS = 1_500L
        internal const val UNAVAILABLE_RETRY_MS = 60_000L
        /** Quiet time after a batch of follows' relay lists before re-planning. */
        internal const val OUTBOX_RELAY_LIST_SETTLE_MS = 5_000L
        /** Failed connects in a row before a feed relay counts as down. */
        internal const val FEED_RELAY_DOWN_AFTER = 3

        /**
         * Asked on the second pass, for referenced notes neither your relays
         * nor the author's carry. Same list as iOS FeedService.fallbackNoteRelays,
         * picked by measurement on 2026-10-01; re-measure with
         * `.scratch/roots/probe5.py` in the Buzz nest before changing it.
         * offchain.pub refused connections on 2026-10-12 and was dropped.
         *
         * relay.nostr.net and relay.fountain.fm are the last stop. On
         * 2026-10-16, of 172 referenced notes still missing after primal and
         * the rest of this list, those two found 112, the best pair of the 20
         * relays tried. A quote in Logen's thread (Plural's, a2f86e95) was on
         * fountain.fm alone.
         */
        /**
         * zap.cooking's own feed relay: curated recipe posts, read-only, no
         * login needed. On 2026-10-17 it answered the Recipes filter with 200
         * recipes from 65 authors; primal had 51 from 9. Logen wants the
         * Recipes tab to use it (iOS RecipeFeedService.zapCookingRelay).
         */
        internal const val ZAP_COOKING_RELAY = "wss://feed.zap.cooking"

        /** [relays], plus [ZAP_COOKING_RELAY] when the feed is Recipes. */
        internal fun relaysForMode(mode: FeedMode, relays: List<String>): List<String> =
            if (mode == FeedMode.RECIPES) (relays + ZAP_COOKING_RELAY).distinct() else relays

        // primus first: a fast index of people in the social graph; never alone (it misses strangers).
        internal val FALLBACK_NOTE_RELAYS = listOf(
            "wss://primus.nostr1.com",
            "wss://nostr.wine",
            "wss://nostr.oxtr.dev",
            "wss://nostr.land",
            "wss://relay.nostrplebs.com",
            "wss://relay.snort.social",
            "wss://relay.primal.net",
            "wss://relay.nostr.net",
            "wss://relay.fountain.fm",
        )
        private const val SEARCH_TIMEOUT_MS = 10_000L
        private const val SEARCH_DEBOUNCE_MS = 400L
        internal const val INTERACTION_SAVE_THROTTLE_MS = 2_000L
        internal const val FLUSH_INTERVAL_STANDARD_MS = 800L
        internal const val FLUSH_INTERVAL_GLOBAL_MS = 50L
        // Longest a batch waits for a drag or fling to settle. Past this it
        // lands anyway, so a long slow drag still sees new pages.
        internal const val SCROLL_FLUSH_HOLD_MS = 1_500L
        private const val NOTE_BATCH_DELAY_MS = 150L
        internal const val STAGGER_RELAY_MS = 200L
        /** How long the feed keeps its sockets open in the background ([pauseGrace]). */
        internal const val PAUSE_GRACE_MS = 60_000L
        internal const val SNAPSHOT_MAX_AGE_MS = 7 * 24 * 60 * 60 * 1000L // 7 days (matches iOS)
        internal const val SNAPSHOT_MAX_NOTES = 200
        internal const val EXTENDED_NETWORK_CACHE_MS = 60 * 60 * 1000L // 1 hour
        // A tally missing a relay's answers is held briefly rather than for the
        // full hour — see loadExtendedNetwork.
        internal const val PARTIAL_EXTENDED_NETWORK_CACHE_MS = 5 * 60 * 1000L // 5 minutes
        // Follows per kind-3 REQ. Matches iOS fetchExtendedNetworkInParallel.
        internal const val EXTENDED_NETWORK_CHUNK = 200
        internal const val MAX_SEEN_IDS = 10_000
        internal const val RECOMPUTE_DEBOUNCE_MS = 50L
        /** Global's stream batches land every 50 ms; gather them into one reply fetch. */
        internal const val THREAD_REPLIES_SETTLE_MS = 500L
        internal const val AVATAR_PREWARM_COUNT = 80 // Warm cache for ~4 screens of visible notes
    }

    /** Off Main on its own thread, one at a time ([ServiceDispatchers]); state the UI also writes goes through [mainScope]. */
    internal val workGate = ServiceDispatchers.gated("feed-service")
    internal val scope = CoroutineScope(SupervisorJob() + workGate)
    /** Same job as [scope], on Main: the Main-confined fields below. */
    internal val mainScope = CoroutineScope(scope.coroutineContext + Dispatchers.Main.immediate)
    internal val processingDispatcher = Dispatchers.Default
    internal val json = Json { ignoreUnknownKeys = true }

    // ── Observable state ──────────────────────────────────────────────

    internal val _feedMode = MutableStateFlow(
        configStore.config.value.defaultFeedMode
            .let { name -> FeedMode.entries.find { it.name == name } }
            ?: FeedMode.FOLLOWING
    )
    val feedMode: StateFlow<FeedMode> = _feedMode.asStateFlow()

    internal val _mediaFeedMode = MutableStateFlow(MediaFeedMode.FOLLOWING)
    val mediaFeedMode: StateFlow<MediaFeedMode> = _mediaFeedMode.asStateFlow()

    /**
     * Following / Global for Articles and Recipes (iOS parity). Global follows
     * the app-wide Web of Trust shield like every Global view.
     */
    internal val _articlesFeedMode = MutableStateFlow(MediaFeedMode.FOLLOWING)
    val articlesFeedMode: StateFlow<MediaFeedMode> = _articlesFeedMode.asStateFlow()
    internal val _recipesFeedMode = MutableStateFlow(MediaFeedMode.FOLLOWING)
    val recipesFeedMode: StateFlow<MediaFeedMode> = _recipesFeedMode.asStateFlow()
    /** Polls' Following / Global, scoped the same way as Articles. */
    internal val _pollsFeedMode = MutableStateFlow(MediaFeedMode.FOLLOWING)
    val pollsFeedMode: StateFlow<MediaFeedMode> = _pollsFeedMode.asStateFlow()
    /** Polls' Open / Closed / All filter. */
    internal val _pollStatusFilter = MutableStateFlow(com.nostrvault.data.model.PollStatusFilter.ALL)
    val pollStatusFilter: StateFlow<com.nostrvault.data.model.PollStatusFilter> = _pollStatusFilter.asStateFlow()

    fun relayTabTrustedPubkeys(): Set<String> = relayTabTrustedPubkeysImpl()

    /**
     * Who counts as inside the web of [recipientHex], one of this device's
     * accounts. The open account: [relayTabTrustedPubkeys], its own narrowed
     * web (AccountWeb). Any other account: the relay's web as saved, which
     * pools every account's follows, as before the narrowing. Its alerts,
     * badge and Vault chip must not be judged by the open account's web.
     */
    fun trustedPubkeysFor(recipientHex: String): Set<String> =
        if (recipientHex.isEmpty() || recipientHex.equals(nostrService.activeHexPubkey, ignoreCase = true)) {
            relayTabTrustedPubkeysImpl()
        } else {
            if (_pooledWotPubkeys.value.isEmpty()) loadWotPubkeys()
            com.nostrvault.util.PublicKeyRegistry.withoutPublic(_pooledWotPubkeys.value) { ownAccountHexes() }
        }

    /**
     * [snapshot] (one account's follower ledger) with each follower marked in
     * or outside [ownerHex]'s web, by the rule the Vault page's Outside filter
     * uses: not you, not whitelisted, not in [trustedPubkeysFor]. Fails closed
     * like it: with no web yet, everyone else is outside.
     */
    fun followersJudged(snapshot: com.nostrvault.data.model.FollowerSnapshot, ownerHex: String): com.nostrvault.data.model.FollowerSnapshot {
        val whitelist = configStore.config.value.whitelistedNpubs?.mapNotNull { nostrService.npubToHex(it) }?.toSet().orEmpty()
        val trusted = trustedPubkeysFor(ownerHex)
        return snapshot.judged { com.nostrvault.data.model.VaultContentFilter.isOutside(it, ownerHex, whitelist, trusted) }
    }

    fun globalTrustSet(): Set<String>? = globalTrustSetImpl()

    /**
     * [relayTabTrustedPubkeys] as a flow: the account's web whatever the
     * Global shield says, for surfaces that are always web-only (a
     * profile's Tagged tab and follower count). Empty until the web loads.
     */
    val webTrustSet: Flow<Set<String>>
        get() = combine(_wotPubkeys, _followedPubkeys, com.nostrvault.util.PublicKeyRegistry.keys) { _, _, _ ->
            relayTabTrustedPubkeys()
        }.distinctUntilChanged()

    internal val _notes = MutableStateFlow<List<FeedNote>>(emptyList())
    val notes: StateFlow<List<FeedNote>> = _notes.asStateFlow()

    // Periodic disk-snapshot persistence (crash safety). Persisting only in
    // pauseFeed() loses the whole session when the process is killed without a
    // lifecycle callback; persist at most once a minute while the feed changes.
    internal var snapshotDirty = false

    /**
     * hash → note id for every blob this device has seen a note reference.
     *
     * Exposed here because the media gallery already holds this service, and
     * because the thing that fills the index is the note stream this service
     * owns. Reading it is what stops "Open Note" on a blob from depending on
     * how far the feed happened to be scrolled — see [BlobNoteIndexStore].
     */
    val blobNoteIndex: StateFlow<Map<String, String>> = blobNoteIndexStore.index

    internal val _filteredNotes = MutableStateFlow<List<FeedNote>>(emptyList())
    val filteredNotes: StateFlow<List<FeedNote>> = _filteredNotes.asStateFlow()

    internal val _filteredMediaNotes = MutableStateFlow<List<FeedNote>>(emptyList())
    val filteredMediaNotes: StateFlow<List<FeedNote>> = _filteredMediaNotes.asStateFlow()

    internal val _parentNotesCache = MutableStateFlow<Map<String, FeedNote>>(emptyMap())
    val parentNotesCache: StateFlow<Map<String, FeedNote>> = _parentNotesCache.asStateFlow()

    /**
     * Quoted addressable events (long-form articles, live streams), keyed by
     * their `naddr:<kind>:<pubkey>:<d>` coordinate.
     *
     * Separate from [_parentNotesCache] because these are not addressed by id:
     * an article is edited in place, so the coordinate is stable while the id
     * of the newest revision is not.
     */
    internal val _quotedAddressCache = MutableStateFlow<Map<String, FeedNote>>(emptyMap())

    /**
     * Every fetched quoted event, keyed by the lookup key its quoting note
     * holds — a hex id or an `naddr:` coordinate, whichever is in
     * `FeedNote.quotedEventIds`.
     *
     * Screens observe this one map rather than the two caches behind it, so a
     * card cannot be looked up by a key the fetcher never stored under, and a
     * screen cannot miss the arrival of a quoted article by watching only the
     * by-id cache.
     */
    val quotedNotes: StateFlow<Map<String, FeedNote>> =
        combine(_parentNotesCache, _quotedAddressCache) { byId, byAddress -> byId + byAddress }
            // The merge copies the whole cache; off Main, so a parent landing
            // mid-scroll does not spend the frame on it.
            .flowOn(Dispatchers.Default)
            .stateIn(scope, SharingStarted.Eagerly, emptyMap())

    internal val _followedPubkeys = MutableStateFlow<List<String>>(emptyList())
    val followedPubkeys: StateFlow<List<String>> = _followedPubkeys.asStateFlow()

    // The mesh only dials people the owner follows (NIP-F1 reader rules).
    // This init sits below _followedPubkeys on purpose: scope runs on
    // Main.immediate, so collect() starts inside the constructor, and in the
    // init block above the field it was still null (crash on every launch).
    init {
        MainStallWatch.start() // debug builds: the main-thread stall bench (LoadTiming)
        scope.launch {
            // You too: your own vault on another device serves your photos.
            // (Not feedAuthorSet: followSet below is still null here.)
            _followedPubkeys.collect { list ->
                val me = nostrService.activeHexPubkey
                com.nostrvault.fips.FipsMediaRouter.follows = if (me.isEmpty()) list.toSet() else list.toSet() + me
            }
        }
    }

    private val followSet = SetOfList<String>()

    /** [followedPubkeys] as a Set, rebuilt only when the list changes. iOS `followedPubkeySet`. */
    internal fun followedPubkeySet(): Set<String> = followSet.of(_followedPubkeys.value)

    /**
     * Whose notes Following shows: your follows plus you. [followedPubkeys]
     * is exactly the published list and no longer holds you, so feeds and
     * trust sets that want your own posts read this.
     */
    internal fun feedAuthorSet(): Set<String> {
        val me = nostrService.activeHexPubkey
        val follows = followedPubkeySet()
        return if (me.isEmpty() || me in follows) follows else follows + me
    }

    /** [feedAuthorSet] in contact-list order, you last; for author filters. */
    fun feedAuthors(): List<String> {
        val me = nostrService.activeHexPubkey
        val follows = _followedPubkeys.value
        return if (me.isEmpty() || me in followedPubkeySet()) follows else follows + me
    }

    /** You and every account on this device, hex: what older builds added to each follow list. */
    internal fun deviceAccountHexes(): Set<String> {
        val config = configStore.config.value
        return buildSet {
            nostrService.activeHexPubkey.takeIf { it.isNotEmpty() }?.let(::add)
            (config.allAccountNpubs() + config.whitelistedNpubs.orEmpty())
                .forEach { npub -> HavenBridge.decodeNpub(npub.trim())?.let(::add) }
        }
    }

    internal val _extendedNetworkPubkeys = MutableStateFlow<List<String>>(emptyList())
    val extendedNetworkPubkeys: StateFlow<List<String>> = _extendedNetworkPubkeys.asStateFlow()

    internal val _isLoadingContacts = MutableStateFlow(false)
    val isLoadingContacts: StateFlow<Boolean> = _isLoadingContacts.asStateFlow()

    internal val _isLoadingExtendedNetwork = MutableStateFlow(false)
    val isLoadingExtendedNetwork: StateFlow<Boolean> = _isLoadingExtendedNetwork.asStateFlow()

    internal val _hasAttemptedContactLoad = MutableStateFlow(false)
    val hasAttemptedContactLoad: StateFlow<Boolean> = _hasAttemptedContactLoad.asStateFlow()

    internal val _isLoadingFeed = MutableStateFlow(false)
    val isLoadingFeed: StateFlow<Boolean> = _isLoadingFeed.asStateFlow()

    internal val _isLoadingPopular = MutableStateFlow(false)
    val isLoadingPopular: StateFlow<Boolean> = _isLoadingPopular.asStateFlow()
    /**
     * Why the last Underrated answer was empty (null once it had notes): a follows-only web turns its empty screen's
     * button into Build your wider network (UnderratedEmptyState).
     */
    internal val _underratedEmptyReason = MutableStateFlow<UnderratedEmptyReason?>(null)
    val underratedEmptyReason: StateFlow<UnderratedEmptyReason?> = _underratedEmptyReason.asStateFlow()

    /** Local DVM feeds being computed now (FeedServiceLocalDvmFeeds.kt), one at a time each. */
    internal val localDvmLoading: MutableSet<FeedMode> = java.util.concurrent.ConcurrentHashMap.newKeySet()

    /**
     * [modeCacheKey] of the local DVM feed whose own result is on screen
     * (landed, or put back from its cache); null when the list is another
     * feed's. Android leaves the previous feed's notes up while a compute
     * runs, so only this says an empty answer would wipe a real result
     * (iOS popularReplacesShown's `showingOld`).
     */
    @Volatile internal var dvmShownKey: String? = null

    /** The re-ask while the trust graph is built (iOS pollForCuratedGraph); one at a time. */
    internal var curatedGraphPoll: kotlinx.coroutines.Job? = null

    /**
     * Underrated shows its list 50 at a time ([LocalDvmFeeds.pageSize]): how
     * many have been asked for (0 = the first page) and how many the filtered
     * list holds. Reset on a feed or account switch.
     */
    @Volatile internal var dvmRevealed = 0
    @Volatile internal var dvmFilteredTotal = 0

    /** Computes the local DVM feed on screen again, keeping the list up meanwhile (Underrated's 10-minute refresh). */
    fun refreshLocalDvmFeed() {
        val mode = _feedMode.value
        if (mode.isLocalDvm) loadLocalDvmFeed(mode)
    }

    internal val _isSyncing = MutableStateFlow(false)
    val isSyncing: StateFlow<Boolean> = _isSyncing.asStateFlow()

    internal val _connectionStatus = MutableStateFlow("Disconnected")
    val connectionStatus: StateFlow<String> = _connectionStatus.asStateFlow()

    internal val _connectionColor = MutableStateFlow("gray")
    val connectionColor: StateFlow<String> = _connectionColor.asStateFlow()

    internal val _newNoteCount = MutableStateFlow(0)
    val newNoteCount: StateFlow<Int> = _newNoteCount.asStateFlow()

    internal val _pendingNotes = MutableStateFlow<List<FeedNote>>(emptyList())
    val pendingNotes: StateFlow<List<FeedNote>> = _pendingNotes.asStateFlow()

    internal val _likedEventIds = MutableStateFlow<Set<String>>(emptySet())
    val likedEventIds: StateFlow<Set<String>> = _likedEventIds.asStateFlow()

    /** The emoji (and kind-7 event) behind each entry of [likedEventIds]. */
    internal val _myReactions = MutableStateFlow<Map<String, EngagementTracker.MyReaction>>(emptyMap())
    val myReactions: StateFlow<Map<String, EngagementTracker.MyReaction>> = _myReactions.asStateFlow()

    /** Reactions this account deleted; see [EngagementTracker.InteractionState.retractedReactionIds]. Main-confined. */
    internal var retractedReactionIds: Set<String> = emptySet()

    /**
     * Per note, the reaction currently being signed. A tap that changes or
     * removes it before signing ends replaces the token, and the stale
     * reaction is then never published. Main-confined.
     */
    internal val pendingReactionTokens = HashMap<String, Any>()

    internal val _repostedEventIds = MutableStateFlow<Set<String>>(emptySet())
    val repostedEventIds: StateFlow<Set<String>> = _repostedEventIds.asStateFlow()

    internal val _zappedEventIds = MutableStateFlow<Map<String, Int>>(emptyMap())
    val zappedEventIds: StateFlow<Map<String, Int>> = _zappedEventIds.asStateFlow()

    internal val _noteStats = MutableStateFlow<Map<String, NoteStats>>(emptyMap())
    val noteStats: StateFlow<Map<String, NoteStats>> = _noteStats.asStateFlow()

    // Saved in the config so they survive a restart, as on iOS. Read from the
    // config, not copied: the config loads from disk after this is built.
    val showReposts: StateFlow<Boolean> = configStore.config.map { it.showReposts }
        .stateIn(scope, SharingStarted.Eagerly, configStore.config.value.showReposts)

    val showReplies: StateFlow<Boolean> = configStore.config.map { it.showReplies }
        .stateIn(scope, SharingStarted.Eagerly, configStore.config.value.showReplies)

    internal val _popularFilter = MutableStateFlow(PopularFilter.ALL)
    val popularFilter: StateFlow<PopularFilter> = _popularFilter.asStateFlow()

    /** The rank line over each Popular post; off until the Ranks button turns it on, as on iOS. */
    private val _showPopularEngagement = MutableStateFlow(false)
    val showPopularEngagement: StateFlow<Boolean> = _showPopularEngagement.asStateFlow()
    fun toggleShowPopularEngagement() { _showPopularEngagement.value = !_showPopularEngagement.value }

    internal val _popularNoteScores = MutableStateFlow<Map<String, Double>>(emptyMap())
    val popularNoteScores: StateFlow<Map<String, Double>> = _popularNoteScores.asStateFlow()
    internal val modeCaches = FeedModeCaches() // Each feed kept for a switch back: FeedServiceModeCache.kt
    /** The feed [notes] holds up to its newest note, and this round's resume point: FeedServiceResumeSince.kt */
    internal var feedNotesKey: String? = null
    internal var roundSinceSec: Long? = null
    internal val roundEoseRelays = HashSet<String>()
    /** This round's relays, frozen at its start, and those whose dial failed in it. */
    internal val roundRelays = HashSet<String>()
    internal val roundFailedRelays = HashSet<String>()
    /** Relays that answered the round [feedNotesKey] was set from; only they may resume. */
    internal val feedNotesRelays = HashSet<String>()
    /** [feedNotesRelays] as frozen at this round's start, with [roundSinceSec]. */
    internal val roundResumeRelays = HashSet<String>()
    /** Account whose notes [_notes] holds; a tab cache is filed only for it (FeedModeCacheDisk.kt). */
    internal var notesAccount: String? = null
    /**
     * Bumped by every reset of the list (clearInMemoryFeedState). A socket or
     * page carries the epoch it was opened in; anything it delivers after a
     * reset is the previous list's, and is dropped.
     */
    @Volatile internal var feedEpoch = 0
    /** Account whose saved Discover / Popular are in [modeCaches]: FeedModeCacheDisk.kt */
    internal var savedModeCachesLoadedFor: String? = null

    /**
     * Replies to the Popular and Global posts, fetched only for Threaded View,
     * by id. Kept out of [notes]: Popular lists top-level posts, and Global's
     * stream rarely carries the replies to what it shows, so without these a
     * threaded card had nothing under it. See [loadFeedThreadReplies].
     */
    internal val _feedThreadReplies = MutableStateFlow<Map<String, FeedNote>>(emptyMap())
    val feedThreadReplies: StateFlow<Map<String, FeedNote>> = _feedThreadReplies.asStateFlow()
    internal val threadRepliesLock = Any()
    /** Post ids already asked about in this list; guarded by [threadRepliesLock]. */
    internal val threadRepliesRequested = HashSet<String>()
    /** Post ids waiting for the worker; guarded by [threadRepliesLock]. */
    internal val threadRepliesPending = LinkedHashSet<String>()
    /** Null when no worker is draining [threadRepliesPending]. */
    internal var threadRepliesJob: Job? = null
    /**
     * Bumped on every reset, so a fetch that outlives its feed's list can't
     * add replies to the next one.
     */
    @Volatile internal var threadRepliesGeneration = 0

    internal val _wotPubkeys = MutableStateFlow<Set<String>>(emptySet())
    val wotPubkeys: StateFlow<Set<String>> = _wotPubkeys.asStateFlow()
    /** One hop past the open account's web ([com.nostrvault.data.model.WebGate.loose]); see FeedServiceWebGate.kt. */
    internal val _wotLoosePubkeys = MutableStateFlow<Set<String>>(emptySet())
    /** The relay's web as saved, every device account pooled ([trustedPubkeysFor] another account). */
    internal val _pooledWotPubkeys = MutableStateFlow<Set<String>>(emptySet())
    internal val pooledWotMemo = PooledWotMemo()
    /** One [loadWotPubkeys] run at a time; a call during a run asks for one more after it. */
    internal val wotLoadGate = RerunGate()
    /**
     * For everyone in the graph past your follows, how many of your follows
     * follow them (the WOT tab's Close layer). Null until the relay's cache
     * carries them.
     */
    internal val _wotVouches = MutableStateFlow<Map<String, Int>?>(null)
    val wotVouches: StateFlow<Map<String, Int>?> = _wotVouches.asStateFlow()

    /**
     * True once the relay's graph file has been read for this account, even
     * if it named nobody. Separates "no graph built yet" from "built and
     * empty because you follow nobody". iOS: FeedService.wotCacheRead.
     */
    internal val _wotCacheRead = MutableStateFlow(false)
    val wotCacheRead: StateFlow<Boolean> = _wotCacheRead.asStateFlow()

    /**
     * The graph is built and names nobody: the account follows no one yet.
     * Global says so, and the Hashtags feed opens up (labelled) so there is
     * somewhere to find people to follow.
     */
    fun hasNoWebOfTrustYet(): Boolean = _wotCacheRead.value && _wotPubkeys.value.isEmpty()

    /**
     * Everyone around the user, for ranking search and mention results after
     * their follows: the relay's Web of Trust graph plus the extended network.
     * iOS: FeedService.webOfTrustForRanking.
     */
    fun webOfTrustForRanking(): Set<String> = _wotPubkeys.value + _extendedNetworkPubkeys.value

    internal val _parentIsNextNote = MutableStateFlow<Set<String>>(emptySet())
    val parentIsNextNote: StateFlow<Set<String>> = _parentIsNextNote.asStateFlow()

    val isInjecting = MutableStateFlow(false)

    // ── Internal state ────────────────────────────────────────────────

    internal val seenIds = LinkedHashSet<String>()
    internal val seenIdsLock = ReentrantLock()
    internal val rawEventCache = ConcurrentHashMap<String, String>()
    internal val injectedEventIds = ConcurrentHashMap.newKeySet<String>()
    internal val feedClients = ConcurrentHashMap<String, WebSocketClient>()

    /**
     * Going to the background closes the feed's sockets only after this
     * grace; back sooner, they are still open and nothing is redialled.
     */
    internal val pauseGrace = PauseGrace(scope, PAUSE_GRACE_MS) {
        teardownAllFeedClients()
        _connectionStatus.value = "Paused"
        _connectionColor.value = "gray"
    }
    // Collector Jobs per feed client (messages + connectionState). Tracked so they
    // can be cancelled on removal — client.messages is a SharedFlow that never
    // completes, so disconnect() alone leaves these coroutines (and the client)
    // pinned in memory forever.
    internal val feedClientJobs = ConcurrentHashMap<String, MutableList<Job>>()

    /**
     * Each feed relay's own socket state, keyed by [FeedRelayHealth.key]. The
     * feed dot reads this; [connectionStatus] alone only says whether the
     * feed has notes (iOS #281).
     */
    internal val _relayStates = MutableStateFlow<Map<String, WebSocketClient.ConnectionState>>(emptyMap())
    val relayStates: StateFlow<Map<String, WebSocketClient.ConnectionState>> = _relayStates.asStateFlow()
    init {
        // Declared above: the Relays page's status book mirrors each feed socket's state.
        RelayStatusRecorder.followFeed(relayStates, scope)
    }
    // Relays whose auxiliary subscriptions (reactions/zaps) have been sent for the
    // current connection. Cleared on disconnect/teardown so reconnects re-send.
    internal val auxSubsSent = ConcurrentHashMap.newKeySet<String>()

    /**
     * Follows the feed relays don't reach, asked on their own write relays:
     * extra relay URL → the follows to ask it for. See [FeedOutboxPlan].
     */
    @Volatile internal var outboxPlan: Map<String, List<String>> = emptyMap()

    /** What [outboxPlan] was built from; null when there is no plan. */
    @Volatile internal var outboxPlanInputs: FeedOutboxPlan.Inputs? = null
    /** Each relay's scroll-back points for Following (FeedServiceScrollBack.kt). */
    internal val scrollBack = FeedScrollBackState()
    /** Follows with no relay list, and the public-relays choice (FeedServicePublicFallback.kt). */
    internal val publicFallback = FollowingPublicFallback()

    /**
     * Feed relays that failed to connect three times running and have not
     * connected since. Kept across load rounds, so the plan stops counting a
     * dead feed relay as reaching anyone (iOS `downRelayKeys`).
     */
    internal val downRelayUrls = ConcurrentHashMap.newKeySet<String>()
    internal val feedConnectFailures = ConcurrentHashMap<String, Int>()

    // Background accumulator
    internal val accumulator = BackgroundAccumulator()
    internal val feedScrolling = MutableStateFlow(false)
    internal val pendingInserts = ArrayList<FeedNote>()
    internal val pendingEngagement = ArrayList<BackgroundAccumulator.Snapshot>()
    internal var mergeJob: Job? = null
    internal var flushScheduled = false
    internal val flushLock = ReentrantLock()
    internal var isInitialLoad = false

    // Contact list content (for safety checks)
    internal var contactListContent: String = ""
    // Every tag of the loaded kind 3, so a publish keeps its `t`/`a` tags and p-tag hints.
    internal var contactListTags: List<List<String>> = emptyList()
    // One follow list signed at a time, each in a later second than the last (see publishContactList).
    internal val contactListPublishMutex = kotlinx.coroutines.sync.Mutex()
    internal val keptFollowsPending = java.util.concurrent.ConcurrentHashMap<String, String>()
    internal val lastContactListCreatedAt = java.util.concurrent.atomic.AtomicLong(0L)
    // The newest real kind 3 this device holds (loaded from relays or signed here), so a Save
    // never edits a copy older than one already seen. See ContactManager.saveBase.
    @Volatile internal var knownContactList: ContactManager.ListCopy? = null
    // Follow edits not yet signed or refused; only the last one to finish sets the shown list.
    internal val contactEditsInFlight = java.util.concurrent.atomic.AtomicInteger(0)
    // created_at of the contact list we last published/committed locally. The
    // relay-fetch overwrite is only accepted when its created_at is >= this value;
    // otherwise the relay copy is older than our latest local edit (e.g. a fresh
    // follow whose publish hasn't propagated) and we keep the local set + re-publish.
    // Primed from the durable following backup (keyed per account) so it survives
    // relaunches and the feed snapshot TTL. @Volatile: written from both the main
    // thread (guard prime / sync bump) and the IO publish coroutine.
    @Volatile
    internal var ownContactListCreatedAt: Long = 0L
    /**
     * created_at of a contact list every relay refused and that was rolled
     * back. The local relay still holds it, so a reload must not take it.
     */
    @Volatile internal var refusedContactListCreatedAt: Long? = null
    // Account key `ownContactListCreatedAt` belongs to; reset across account
    // switches so a previous account's timestamp can't block the new account.
    @Volatile
    internal var ownContactListAccountKey: String = ""

    // Bumped at the start of every loadContactList() call; a call only commits its
    // result if this still matches the value it captured. loadContactList() has no
    // job-cancellation tracking, so two overlapping calls (e.g. one still in flight
    // from just before an account switch, another started right after) previously
    // had last-to-resolve win regardless of which account it actually queried for.
    @Volatile
    internal var contactLoadGeneration: Int = 0

    // Account snapshots (in-memory)
    private val accountSnapshots = ConcurrentHashMap<String, AccountFeedSnapshot>()

    // Interaction state persistence
    internal var lastInteractionSaveTime = 0L
    internal var interactionSaveJob: Job? = null
    internal var interactionSaveScheduled = false

    // Scroll position tracking for snapshot persistence
    internal var _savedScrollIndex = 0
    internal var _savedScrollOffset = 0

    internal val _restoredScrollPosition = MutableStateFlow<ScrollPosition?>(null)
    val restoredScrollPosition: StateFlow<ScrollPosition?> = _restoredScrollPosition.asStateFlow()

    // Tab re-selection scroll-to-top event
    private val _scrollToTopRequest = MutableSharedFlow<Unit>(extraBufferCapacity = 1)
    val scrollToTopRequest: SharedFlow<Unit> = _scrollToTopRequest.asSharedFlow()

    // Condensed-bar relay action: open the relay dashboard sheet (iOS parity with
    // the collapsed antenna's openRelayDashboard). DashboardScreen subscribes.
    private val _relayDashboardRequest = MutableSharedFlow<Unit>(extraBufferCapacity = 1)
    val relayDashboardRequest: SharedFlow<Unit> = _relayDashboardRequest.asSharedFlow()

    // Optimistic note insertion: emitted immediately when a note is signed,
    // before relay confirmation. NoteDetailViewModel subscribes to show replies inline.
    private val _optimisticNote = MutableSharedFlow<FeedNote>(extraBufferCapacity = 8)
    val optimisticNote: SharedFlow<FeedNote> = _optimisticNote.asSharedFlow()

    fun emitOptimisticNote(note: FeedNote) {
        _optimisticNote.tryEmit(note)
    }

    // Extended network caching
    internal var lastExtendedNetworkLoadTime = 0L
    /** True when the last extended-network tally ended on a relay timeout. */
    internal var extendedNetworkWasPartial = false
    /** The extended-network load in flight and the follows it tallies; callers share it. */
    internal var extendedNetworkLoad: Pair<List<String>, Deferred<Unit>>? = null

    // Guards loadMore() against re-entry from scroll-triggered re-fires
    internal val isLoadingMore = AtomicBoolean(false)

    /** True while an older page is being fetched; the feed's spinner and retry key. */
    internal val _loadingOlder = MutableStateFlow(false)
    val loadingOlder: StateFlow<Boolean> = _loadingOlder.asStateFlow()

    // Search debounce
    private var searchDebounceJob: Job? = null

    // Filter recomputation coalescing
    internal var recomputeJob: Job? = null

    // ══════════════════════════════════════════════════════════════════
    // Lifecycle
    // ══════════════════════════════════════════════════════════════════

    /** Set once a launch prewarm put the disk snapshot on screen. See [prewarmFromCache]. */
    @Volatile internal var cachedFeedRestored = false
    @Volatile internal var initialLoadStarted = false
    internal var prewarmJob: Job? = null

    fun startInitialLoad() { startInitialLoadImpl() }

    /** Shows the cached feed before the relay is ready. iOS `prewarmFromCache`. */
    fun prewarmFromCache() { prewarmFromCacheImpl() }

    /** Whether the relay coming up should start the feed's first load. */
    fun needsInitialLoad(): Boolean =
        shouldStartInitialLoad(_notes.value.isEmpty(), cachedFeedRestored, initialLoadStarted)

    fun refresh() { refreshImpl() }

    fun forceReload() { forceReloadImpl() }

    fun switchMode(mode: FeedMode) { switchModeImpl(mode) }

    fun setLongFormFeedMode(feed: FeedMode, mode: MediaFeedMode) { setLongFormFeedModeImpl(feed, mode) }

    fun setMediaFeedMode(mode: MediaFeedMode) { setMediaFeedModeImpl(mode) }

    fun pauseFeed() { pauseFeedImpl() }

    fun resumeFeed() { resumeFeedImpl() }

    // ══════════════════════════════════════════════════════════════════
    // Contact list management
    // ══════════════════════════════════════════════════════════════════

    /**
     * Follow / unfollow taps made before the follow list had loaded. Applied, in
     * order, once it has (parity with iOS #160): publishing a list before then
     * could replace the real one on every relay, and the tap used to be dropped
     * without a word.
     */
    internal data class PendingFollow(val pubkey: String, val follow: Boolean, val account: String)
    internal val pendingFollowActions = mutableListOf<PendingFollow>()

    /**
     * The user's real follow list is known for this account (see
     * ContactManager.loadConfirmsList). Until it is, follow / unfollow never
     * publish: a timed-out load leaves an empty or partial list in memory, and
     * publishing it would replace every follow on every relay (iOS #180).
     */
    private val _contactListConfirmed = MutableStateFlow(false)
    internal var contactListConfirmed: Boolean
        get() = _contactListConfirmed.value
        set(value) { _contactListConfirmed.value = value }

    /**
     * The real follow list has loaded for the active account: the same test
     * Follow uses before it publishes. Until then the follow list can read
     * empty for someone who follows hundreds. iOS: FeedService.followListIsKnown.
     */
    val followListIsKnown: StateFlow<Boolean> = combine(
        _hasAttemptedContactLoad, _isLoadingContacts, _contactListConfirmed,
    ) { attempted, loading, confirmed ->
        contactManager.mayPublishFollowList(attempted, loading, confirmed)
    }.stateIn(scope, SharingStarted.Eagerly, false)

    suspend fun scanRelaysForKind3(ownerHex: String = nostrService.activeHexPubkey): List<Kind3Event> = scanRelaysForKind3Impl(ownerHex)

    // ══════════════════════════════════════════════════════════════════
    // Extended network (discovery mode)
    // ══════════════════════════════════════════════════════════════════

    suspend fun countExtendedNetwork(): Int = countExtendedNetworkImpl()

    /** Set by the feed list while a drag or fling is in progress. */
    fun setFeedScrolling(active: Boolean) {
        feedScrolling.value = active
    }

    /** The active account's blocked people, as hex pubkeys. */
    fun blockedHexForActiveAccount(): Set<String> {
        val npubs = configStore.config.value.blockedForActiveAccount()
        blockedHexMemo?.let { (key, hex) -> if (key == npubs) return hex }
        val hex = npubs.mapNotNull { nostrService.npubToHex(it) }.toSet()
        // Kept only when every npub decoded: before the native library loads,
        // npubToHex gives null, and that partial set must not stick.
        if (hex.size == npubs.toSet().size) blockedHexMemo = npubs to hex
        return hex
    }

    /**
     * The last block list and its hex keys. Every fetched note asks for this,
     * and decoding each blocked npub every time was a fifth of the bech32 work
     * in the first seconds after launch (Moto check 11-01).
     */
    @Volatile private var blockedHexMemo: Pair<List<String>, Set<String>>? = null

    fun visiblePendingCount(pending: List<FeedNote>): Int = visiblePendingCountImpl(pending)

    /**
     * Detected language per note id ("" = could not be told). Only filled
     * while the Global feed is narrowed to some languages. Concurrent because
     * a cancelled recompute can still be finishing on another thread.
     */
    internal val noteLanguageCache = ConcurrentHashMap<String, String>()

    fun setGlobalShowsEveryone(on: Boolean) { setGlobalShowsEveryoneImpl(on) }

    fun setGlobalFeedLanguages(codes: List<String>) { setGlobalFeedLanguagesImpl(codes) }

    fun setShowReposts(show: Boolean) { setShowRepostsImpl(show) }

    fun setShowReplies(show: Boolean) { setShowRepliesImpl(show) }

    fun setPollStatusFilter(filter: com.nostrvault.data.model.PollStatusFilter) { setPollStatusFilterImpl(filter) }

    /**
     * Reloads the trust graph whenever the relay rewrites wot_cache.json. The
     * relay builds the graph in the background after it boots — usually after
     * the feed has already read the file (or found none) — so without this a
     * first launch kept Global and Discovery empty until the user happened to
     * refresh. Held in a field: a FileObserver stops when it is collected.
     */
    internal var wotCacheObserver: FileObserver? = null

    fun loadWotPubkeys() { loadWotPubkeysImpl() }

    // ══════════════════════════════════════════════════════════════════
    // Following / unfollowing
    // ══════════════════════════════════════════════════════════════════

    /** [keep]: a guide follow, never rolled back and retried quietly ([KeptFollow]). */
    fun followUser(pubkey: String, undo: (() -> Unit)? = null, keep: Boolean = false): Result<Unit> = followUserImpl(pubkey, undo, keep)

    fun unfollowUser(pubkey: String, undo: (() -> Unit)? = null): Result<Unit> = unfollowUserImpl(pubkey, undo)

    /** Follows all of [pubkeys] in one list, for [account] only; [label] names them on the pill. */
    suspend fun followMany(pubkeys: List<String>, account: String, label: String) = followManyImpl(pubkeys, account, label)

    /** Check if a pubkey is in the followed list. */
    fun isFollowing(pubkey: String): Boolean =
        pubkey in followedPubkeySet()

    /** Alias for followUser(), used by ProfileViewModel. */
    fun followPubkey(pubkey: String) { followUser(pubkey) }

    /** Alias for unfollowUser(), used by ProfileViewModel. */
    fun unfollowPubkey(pubkey: String) { unfollowUser(pubkey) }

    fun restoreContactList(pTags: List<List<String>>, content: String) { restoreContactListImpl(pTags, content) }

    // ══════════════════════════════════════════════════════════════════
    // User moderation
    // ══════════════════════════════════════════════════════════════════

    fun blockUser(hexPubkey: String) { blockUserImpl(hexPubkey) }

    fun unblockUser(hexPubkey: String) { unblockUserImpl(hexPubkey) }

    fun isBlocked(hexPubkey: String): Boolean {
        val npub = nostrService.hexToNpub(hexPubkey) ?: return false
        return npub in configStore.config.value.blockedForActiveAccount()
    }

    fun applyPendingNotes() { applyPendingNotesImpl() }

    // ── Scroll position tracking ─────────────────────────────────

    fun updateScrollPosition(index: Int, offset: Int) {
        _savedScrollIndex = index
        _savedScrollOffset = offset
    }

    fun clearRestoredScrollPosition() {
        _restoredScrollPosition.value = null
    }

    fun requestRelayDashboard() {
        _relayDashboardRequest.tryEmit(Unit)
    }


    fun requestScrollToTop() {
        _scrollToTopRequest.tryEmit(Unit)
    }

    // Thread grouping resolves every missing ancestor through findNote, so a
    // scan of the whole feed per lookup kept the UI thread busy for seconds.
    // Rebuilt once per notes list; the first note with the id as its own wins,
    // then the first repost carrying it.
    @Volatile internal var noteIndex: Pair<List<FeedNote>, Map<String, FeedNote>>? = null
    @Volatile internal var quotedAddressIdIndex: Pair<Map<String, FeedNote>, Map<String, FeedNote>>? = null

    /**
     * Builds the note index for the current list, so the next lookup on Main
     * does not. The feed calls it off Main when its list changes.
     */
    fun warmNoteIndex() {
        noteIndex()
    }

    fun findNote(id: String): FeedNote? = findNoteImpl(id)

    fun quoteTarget(id: String): FeedNote? = quoteTargetImpl(id)

    fun cacheNote(note: FeedNote) { cacheNoteImpl(note) }

    // ══════════════════════════════════════════════════════════════════
    // Note fetching (threading)
    // ══════════════════════════════════════════════════════════════════

    /**
     * Referenced notes (thread roots, parents, quotes) no relay returned after
     * both passes. Thread cards drop their "Loading the start of this
     * thread…" line for these instead of showing it forever.
     */
    internal val _unavailableNoteIds = MutableStateFlow<Set<String>>(emptySet())
    val unavailableNoteIds: StateFlow<Set<String>> = _unavailableNoteIds.asStateFlow()

    /**
     * When each id was given up on. Unavailable is not forever: past
     * [UNAVAILABLE_RETRY_MS] the next request asks again, so a launch on a bad
     * network doesn't hide those notes for the rest of the session.
     */
    internal val unavailableSince = ConcurrentHashMap<String, Long>()

    /** Ids queued for the next lookup (guarded by its own monitor), or being looked up right now. */
    internal val noteFetchLanes = NoteFetchLanes()
    internal val noteFetchInFlight = ConcurrentHashMap.newKeySet<String>()
    /** The parent cache is trimmed once it passes this. See [ReferencedNoteCache]. */
    @Volatile internal var parentCacheTrimAt = ReferencedNoteCache.FLOOR

    /** Authors whose relay list was already requested, so each is asked once. */
    internal val relayListRequested = ConcurrentHashMap.newKeySet<String>()

    /**
     * Thread cards ask for their root one at a time as they compose. Queue
     * them and look up the batch together, so a screenful of cards shares
     * one REQ per relay instead of a socket fan-out each.
     */
    fun fetchMissingNote(id: String) = fetchMissingNotesBatch(listOf(id))

    fun fetchMissingNotesBatch(ids: List<String>, nearScreen: Boolean = false) { fetchMissingNotesBatchImpl(ids, nearScreen) }

    // ══════════════════════════════════════════════════════════════════
    // Quoted note resolution (embedded nostr:note1/nevent1 previews)
    // ══════════════════════════════════════════════════════════════════

    fun quotedNoteFor(identifier: String): FeedNote? = quotedNoteForImpl(identifier)

    fun fetchMissingQuotedNotes(identifiers: List<String>, nearScreen: Boolean = false) { fetchMissingQuotedNotesImpl(identifiers, nearScreen) }

    suspend fun resolveAddress(coordinate: QuoteRef.Coordinate, timeoutMs: Long = 8_000, settleMs: Long = 600): FeedNote? = resolveAddressImpl(coordinate, timeoutMs, settleMs)

    fun fetchMissingQuotedProfiles(identifiers: List<String>) { fetchMissingQuotedProfilesImpl(identifiers) }

    /** Who reacted, zapped and reposted one note. See FeedServiceEngagementDetails.kt. */
    fun fetchEngagementDetails(noteId: String, callback: (EngagementDetails) -> Unit) =
        loadEngagementDetails(noteId, callback)

    /** Thread Stats: the same for every note in a thread. See FeedServiceEngagementDetails.kt. */
    fun fetchThreadEngagement(noteIds: List<String>, callback: (Map<String, EngagementDetails>) -> Unit) =
        loadThreadEngagement(noteIds, callback)

    // ══════════════════════════════════════════════════════════════════
    // Cache management
    // ══════════════════════════════════════════════════════════════════

    fun cacheRawEvent(id: String, eventJson: String) {
        rawEventCache[id] = eventJson
    }

    fun getCachedRawEvent(id: String): String? = rawEventCache[id]

    // ══════════════════════════════════════════════════════════════════
    // ViewModel convenience methods (aliases)
    // ══════════════════════════════════════════════════════════════════

    /** Alias for switchMode(), used by FeedViewModel. */
    fun switchFeedMode(mode: FeedMode) = switchMode(mode)

    /** Alias for loadMore(), used by FeedViewModel. */
    fun loadOlderNotes() = loadMore()

    /** [emojiTag] is a custom emoji's NIP-30 tag, sent along with [emoji] as its `:shortcode:`. */
    fun likeNote(noteId: String, emoji: String? = null, tags: List<List<String>>? = null, emojiTag: List<String>? = null) { likeNoteImpl(noteId, emoji, tags, emojiTag) }

    fun repostNote(noteId: String) { repostNoteImpl(noteId) }

    // Last in the class on purpose: Kotlin runs initializers in source order,
    // and a collector started here can run before the constructor returns.
    // `withContext(Dispatchers.IO)` does not suspend when its block finishes
    // first, as loading a missing interaction-state file does on a new
    // install, so the observer went on to read `_myReactions` while it was
    // still null and the app crashed at launch. Every field must exist first.
    init { startObservers() }

    // Last in the class: everything above is assigned, so the work launched
    // during construction can start now (ServiceDispatchers.ConstructionGate).
    init { workGate.open() }
}

// AccumulatorBatch replaced by BackgroundAccumulator.Snapshot in FeedServiceTypes.kt
