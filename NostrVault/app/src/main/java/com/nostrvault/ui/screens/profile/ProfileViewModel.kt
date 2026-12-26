package com.nostrvault.ui.screens.profile

import com.nostrvault.ui.components.ZapFlight
import androidx.lifecycle.SavedStateHandle
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.service.blockPrivately
import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.NoteStats
import com.nostrvault.data.remote.LookupSocketPool
import com.nostrvault.service.FeedFilterEngine
import com.nostrvault.service.FeedService
import com.nostrvault.service.NostrService
import com.nostrvault.service.fetchOpenedProfile
import com.nostrvault.service.hidesDeleted
import com.nostrvault.service.withoutDeletedNotes
import com.nostrvault.service.ZapSendService
import com.nostrvault.service.lookupRelayList
import com.nostrvault.service.profileRelayUrls
import com.nostrvault.service.relayloading.*
import com.nostrvault.service.firstDistinctRelays
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import javax.inject.Inject

/**
 * ViewModel for a user's profile screen — ports iOS ProfileView.
 * Loads profile metadata, the author's notes/reposts/long-form, tagged notes,
 * follower/following counts, and drives a persistent [NostrService.ProfileStream]
 * with infinite-scroll pagination.
 */
@OptIn(ExperimentalCoroutinesApi::class)
@HiltViewModel
class ProfileViewModel @Inject constructor(
    savedStateHandle: SavedStateHandle,
    private val nostrService: NostrService,
    private val feedService: FeedService,
    private val pendingPostManager: com.nostrvault.service.PendingPostManager,
    private val zapSendService: ZapSendService,
    private val configStore: ConfigStore,
    private val engagementStore: com.nostrvault.service.ProfileEngagementStore,
    private val blossomService: com.nostrvault.service.BlossomService,
    private val mediaCacheService: com.nostrvault.service.MediaCacheService,
    private val mediaSaveService: com.nostrvault.service.MediaSaveService,
    private val notificationManager: com.nostrvault.ui.notification.NotificationManager,
    dmService: com.nostrvault.service.DMService,
    private val walletStatus: com.nostrvault.service.WalletStatus,
) : ViewModel() {

    /** Unread messages across your DMs, for the dot on your profile's Messages button. */
    val unreadDMCount: StateFlow<Int> = dmService.totalUnreadCountFlow


    /**
     * Likes, reposts, replies, quotes and zap sats under each post, by post
     * id; read with [com.nostrvault.service.ProfileEngagementStore.engagement].
     */
    val engagementLedgers = engagementStore.ledgers

    fun engagementFor(ledgers: Map<String, com.nostrvault.data.model.EngagementLedger>, id: String) =
        engagementStore.engagement(ledgers, id)

    /**
     * Counts for the posts on screen, fetched as they appear. The tagged tab
     * is other people's posts, so it is left out, and the media grid has no
     * buttons to put them on. A repost is counted on the note it reposted.
     */
    fun loadEngagement(force: Boolean = false) {
        // One query at a time: notes stream in, and each new one restarts it
        // with the whole list rather than adding another (iOS cancels too).
        // A pull-to-refresh cut short by a restart keeps its force.
        engagementJob?.cancel()
        val forced = force || engagementForcePending
        engagementForcePending = forced
        engagementJob = viewModelScope.launch {
            if (!forced) delay(ENGAGEMENT_DEBOUNCE_MS)
            // Read after the wait, so a tab switch can't pair the new tab
            // with the old tab's notes.
            val pk = _pubkey.value
            val section = _selectedSection.value
            val notes = filteredNotes.value
            if (pk.isEmpty() || section == ProfileSection.TAGGED || section == ProfileSection.MEDIA || notes.isEmpty()) {
                engagementForcePending = false
                return@launch
            }
            engagementStore.load(notes.map { it.effectiveEventId }, author = pk, force = forced)
            engagementForcePending = false
        }
    }
    private var engagementJob: kotlinx.coroutines.Job? = null
    private var engagementForcePending = false

    companion object {
        /** Posts arriving within this long of each other share one count query. */
        private const val ENGAGEMENT_DEBOUNCE_MS = 300L
        /** How long a profile waits for its relay list before giving up on the outbox. */
        private const val OUTBOX_WAIT_MS = 30_000L
        /** Spinner cap: two tries of relay list wait + EOSE wait, plus slack. */
        private const val FIRST_LOAD_CAP_MS = 2 * (ProfileFirstLoad.LIST_WAIT_MS + ProfileFirstLoad.EOSE_WAIT_MS) + 2_000L
    }

    /** The Shop tab: this person's marketplace listings. */
    private val shop = com.nostrvault.service.SellerListingsLoader(
        viewModelScope, nostrService, isBlocked = { feedService.isBlocked(it) },
    )
    val shopListings = shop.listings
    val shopLoading = shop.isLoading
    fun reloadShop() {
        if (_pubkey.value.isNotEmpty()) shop.load(_pubkey.value, force = true)
    }

    /** Which section tabs show; the late ones come in together. */
    private val tabReveal = ProfileTabReveal(viewModelScope)
    val visibleSections = tabReveal.visible
    fun setOpensAsTab(value: Boolean) { tabReveal.opensAsTab.value = value }

    /** This person's articles, diVines and music, each a tab when they have any. */
    private val extras = ProfileExtrasLoader(tabReveal.extrasScope, nostrService)
    val articles = extras.articles
    val reels = extras.reels
    val tracks = extras.tracks
    val nostrTracks = extras.nostrTracks
    val playlists = extras.playlists
    /** Wavlake and Nostr songs together, for whether the Music tab shows. */
    private val allSongs: kotlinx.coroutines.flow.StateFlow<List<Any>> =
        kotlinx.coroutines.flow.combine(tracks, nostrTracks) { a, b -> a + b }
            .stateIn(viewModelScope, kotlinx.coroutines.flow.SharingStarted.Eagerly, emptyList())

    private fun loadExtras(pubkey: String, force: Boolean = false) {
        val config = configStore.config.value
        val relayUp = com.nostrvault.relay.RelayForegroundService.relayStatus.value ==
            com.nostrvault.relay.RelayForegroundService.RelayStatus.RUNNING
        val relays = ProfileExtras.relays(
            ownRelay = config.nostrURL?.takeIf { relayUp },
            feedRelays = config.activeFeedRelays,
            outbox = nostrService.outboxRelays.value[pubkey].orEmpty(),
        )
        tabReveal.extrasLoadStarting()
        extras.load(pubkey, relays, force)
        tabReveal.extrasLoadStarted()
        // Their outbox once it is known (the stream fetches an uncached list), not only if it was cached.
        outboxWatch?.cancel()
        outboxWatch = viewModelScope.launch {
            withTimeoutOrNull(OUTBOX_WAIT_MS) {
                nostrService.outboxRelays.map { it[pubkey].orEmpty().firstDistinctRelays() }.distinctUntilChanged()
                    .collect { extras.addRelays(pubkey, it) }
            }
        }
    }
    private var outboxWatch: kotlinx.coroutines.Job? = null

    private val _zapBursts = MutableSharedFlow<Unit>(extraBufferCapacity = 1)
    /** One per profile zap that went through: the zap button's burst (iOS ZapBurstView). */
    val zapBursts: SharedFlow<Unit> = _zapBursts.asSharedFlow()

    fun npubToHex(npub: String): String? = nostrService.npubToHex(npub)

    /** Makes [note] resolvable by id for the article reader; returns that id. */
    fun prepareOpen(note: FeedNote): String {
        feedService.cacheNote(note)
        return note.id
    }

    private val _pubkey = MutableStateFlow(savedStateHandle.get<String>("pubkey") ?: "")
    val pubkey: String get() = _pubkey.value

    val profile: StateFlow<FeedProfile?> = _pubkey.flatMapLatest { pk ->
        nostrService.profiles.map { it[pk] }
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), null)

    /** Their posts, and the ones that tag them, each in date order: a list may stop, never jump (Logen 12-23). */
    private val ownList = ProfileTimeline()
    private val taggedList = ProfileTimeline()
    val profileNotes: StateFlow<List<FeedNote>> = ownList.shown
    val taggedNotes: StateFlow<List<FeedNote>> = taggedList.shown

    val noteStats: StateFlow<Map<String, NoteStats>> = feedService.noteStats
    val likedEventIds: StateFlow<Set<String>> = feedService.likedEventIds
    val repostedEventIds: StateFlow<Set<String>> = feedService.repostedEventIds
    val profiles: StateFlow<Map<String, FeedProfile>> = nostrService.profiles

    private val _selectedSection = MutableStateFlow(ProfileSection.NOTES)
    val selectedSection: StateFlow<ProfileSection> = _selectedSection.asStateFlow()

    private val _isFollowing = MutableStateFlow(false)
    val isFollowing: StateFlow<Boolean> = _isFollowing.asStateFlow()

    private val _isOwnProfile = MutableStateFlow(false)
    val isOwnProfile: StateFlow<Boolean> = _isOwnProfile.asStateFlow()

    private val _followsMe = MutableStateFlow(false)
    val followsMe: StateFlow<Boolean> = _followsMe.asStateFlow()

    private val _isBlocked = MutableStateFlow(false)
    val isBlocked: StateFlow<Boolean> = _isBlocked.asStateFlow()

    /** `123 Following` and `1.3k Followers` (see [FollowCounts]). */
    private val _followCounts = MutableStateFlow(FollowCounts())
    internal val followCounts: StateFlow<FollowCounts> = _followCounts.asStateFlow()

    private val _isLoading = MutableStateFlow(true)
    val isLoading: StateFlow<Boolean> = _isLoading.asStateFlow()

    val hasMoreNotes: StateFlow<Boolean> = ownList.hasMore
    val hasMoreTagged: StateFlow<Boolean> = taggedList.hasMore

    /** Transient user-facing message (zap / block result). */

    /** The default zap amount from Wallet settings, in sats (iOS `defaultZapSats`). */
    val defaultZapSats: Int get() = com.nostrvault.ui.components.quickZapSats(configStore.config.value.defaultZapAmount)

    private val blockedHex: Flow<Set<String>> =
        configStore.config.map { feedService.blockedHexForActiveAccount() }.distinctUntilChanged()

    /**
     * Tagged lists other people's notes, so it passes the block list and
     * your web ([ProfileWebRules.allowsTagged]), whatever the Global shield
     * says: strangers and blocked people are left out, you always show.
     * Fails closed on an empty web.
     */
    private val shownTagged: Flow<List<FeedNote>> = combine(
        taggedNotes,
        feedService.webTrustSet,
        blockedHex,
        ::allowedTagged,
    )

    /** The web the Tagged tab was last filtered with. */
    @Volatile private var taggedWeb: Set<String> = emptySet()
    private fun allowedTagged(tagged: List<FeedNote>, web: Set<String>, blocked: Set<String>): List<FeedNote> {
        taggedWeb = web
        val always = setOf(nostrService.activeHexPubkey).filter { it.isNotEmpty() }.toSet()
        return tagged.filter { !FeedFilterEngine.involvesBlocked(it, blocked) && ProfileWebRules.allowsTagged(it, web, always) }
    }

    /** The person's own notes, with reposts of blocked people left out (the Reposts tab). */
    private val shownNotes: Flow<List<FeedNote>> = combine(profileNotes, blockedHex) { notes, blocked ->
        ProfileWebRules.withoutBlockedReposts(notes, blocked, _pubkey.value)
    }

    val filteredNotes: StateFlow<List<FeedNote>> = combine(
        shownNotes,
        shownTagged,
        _selectedSection,
    ) { notes, tagged, section -> sectionNotes(section, notes, tagged) }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())

    /** The notes [section] lists, out of the profile's own notes and the tagged ones. */
    private fun sectionNotes(section: ProfileSection, notes: List<FeedNote>, tagged: List<FeedNote>): List<FeedNote> =
        when (section) {
            // Matches iOS ProfileView sections: reposts have their own tab,
            // Media is this person's own media whether posted or replied with.
            ProfileSection.NOTES -> notes.filter { !it.isReply && !it.isProfileRepost }
            ProfileSection.MEDIA -> notes.filter { it.isProfileMedia }
            ProfileSection.REPLIES -> notes.filter { it.isReply && !it.isProfileRepost }
            ProfileSection.REPOSTS -> notes.filter { it.isProfileRepost }
            ProfileSection.TAGGED -> tagged.filter { it.pubkey != _pubkey.value }
            // Listings are not notes; the Shop tab reads [shopListings].
            ProfileSection.SHOP -> emptyList()
            // Not notes either; these tabs read [extras].
            ProfileSection.ARTICLES, ProfileSection.DIVINES, ProfileSection.MUSIC -> emptyList()
        }

    val counts: StateFlow<ProfileCounts> = combine(
        shownNotes,
        shownTagged,
    ) { notes, tagged ->
        ProfileCounts(
            notes = notes.count { !it.isReply && !it.isProfileRepost },
            media = notes.count { it.isProfileMedia },
            replies = notes.count { it.isReply && !it.isProfileRepost },
            reposts = notes.count { it.isProfileRepost },
            tagged = tagged.count { it.pubkey != _pubkey.value },
        )
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), ProfileCounts())

    // Where the follow numbers come from (see fetchFollowCounts). Declared
    // before init, which reaches loadProfile().
    private val followSources = ProfileWebFollowers(feedService, nostrService, configStore)
    private var followCountsJob: kotlinx.coroutines.Job? = null
    /** Vertex's answer for this profile; it wins over every other source. */
    @Volatile private var vertexCounts: com.nostrvault.data.model.VertexReputation.Reply.Followers? = null
    /** Their contact list's length. */
    @Volatile private var contactCount: Int? = null
    /** The largest follower count a relay COUNT or your ledger gave; null when none did. */
    @Volatile private var countedFollowers: Int? = null
    /** Followers in your web: your ledger's (exact), else counted from [linkedFollowers] and the relay sample. */
    @Volatile private var inWebFollowers: Int? = null
    @Volatile private var ownLedgerLoaded = false
    @Volatile private var linkedFollowers: List<String> = emptyList()
    @Volatile private var countedWeb: Set<String> = emptySet()
    private var inWebJob: kotlinx.coroutines.Job? = null

    /** Their own posts that may name them too: they take places in a Tagged page without being on that tab. */
    private val selfTagged: MutableSet<String> = java.util.Collections.synchronizedSet(mutableSetOf())
    private val followerPubkeys = mutableSetOf<String>()
    private var stream: NostrService.ProfileStream? = null

    /** A stream is open to page on to page on. */
    private val _streamOpen = MutableStateFlow(false)
    /** This profile marked open, so its header skips the emit debounce (fix 7); first pages on disk (fix 2). */
    private val openMark = nostrService.openProfiles.Mark()
    private val pageCache = com.nostrvault.data.local.ProfilePageCache.shared
    /** Asks for the pages. */
    private val pager = ProfilePager(viewModelScope, ownList, taggedList, EnginePages(), ::visibleCount, { _selectedSection.value }, ::keepPage)
    // Declared before init: loadProfile() can reach startStream() while the constructor is still running.

    init {
        tabReveal.bind(_selectedSection, articles, reels, allSongs, shop.isLoading, shop.listings)
        if (_pubkey.value.isNotEmpty()) {
            loadProfile()
            shop.load(_pubkey.value)
            loadExtras(_pubkey.value)
        }
        // Quoted notes, their authors and mentioned people for the list (fix 6).
        viewModelScope.launch {
            ProfileQuoteAsks.collect(filteredNotes, feedService.quotedNotes, { nostrService.profiles.value },
                askNotes = { feedService.fetchMissingQuotedNotes(it) }, askPeople = { nostrService.fetchMissingProfiles(it) })
        }
        ProfileOwnPosts.follow(viewModelScope, feedService.optimisticNote, pendingPostManager.withdrawn, { _pubkey.value }, ::addNote) { id ->
            ownList.drop(id)
        }
        // Follow / Unfollow reads the real list, as iOS does: a tap queued
        // until the list loads, or a publish rolled back, shows as it is.
        viewModelScope.launch {
            combine(_pubkey, feedService.followedPubkeys) { pk, followed -> pk.isNotEmpty() && pk in followed }
                .collect { _isFollowing.value = it }
        }
        // Block reads the active account's block list too, so a block from
        // anywhere (the avatar menu on one of their posts, a Media tile)
        // shows in the header at once.
        viewModelScope.launch {
            combine(_pubkey, configStore.config) { pk, _ -> pk.isNotEmpty() && feedService.isBlocked(pk) }
                .distinctUntilChanged()
                .collect { _isBlocked.value = it }
        }
        // Blocking shuts their shop as you block, and unblocking fetches it
        // again, rather than on the next visit.
        viewModelScope.launch {
            _isBlocked.drop(1).distinctUntilChanged().collect {
                if (_pubkey.value.isNotEmpty()) reloadShop()
            }
        }
    }

    fun setPubkey(pubkey: String) {
        if (_pubkey.value != pubkey && pubkey.isNotEmpty()) {
            _pubkey.value = pubkey
            resetLoadedState()
            _selectedSection.value = ProfileSection.NOTES
            loadProfile()
            shop.load(pubkey)
            loadExtras(pubkey)
            tabReveal.reset()
        }
    }

    /** Drops the stream and everything it loaded, for a fresh load. */
    private fun resetLoadedState() {
        closeStream()
        pager.reset()
        selfTagged.clear(); followerPubkeys.clear()
        vertexCounts = null
        contactCount = null
        countedFollowers = null
        inWebFollowers = null
        ownLedgerLoaded = false
        linkedFollowers = emptyList()
        _followCounts.value = FollowCounts(network = followSources.vertexOn)
        _followsMe.value = false
        emptyTabPaging.reset()
    }

    /** What waits for the relays goes on waiting: only their answers let it on. */
    private fun closeStream() {
        stream?.close(); stream = null; _streamOpen.value = false
        pager.close()
    }

    /** A refresh is running; a second tap waits for it. */
    private var refreshing = false

    /**
     * Fetched fresh, in place: a new stream adds what is new while the
     * notes, counts and tabs on screen stay, so the page never blanks and
     * refills. Re-tapping the Profile tab runs it, the iPhone's way to
     * refresh your own profile (pulling down opens Edit Profile). iOS
     * ProfileFeedLoader.refresh(shop:extras:).
     */
    fun refresh() {
        val pk = _pubkey.value
        if (pk.isEmpty() || refreshing) return
        refreshing = true
        closeStream()
        ownList.bringBackAside(); taggedList.bringBackAside()
        nostrService.fetchMissingProfiles(listOf(pk), force = true)
        loadEngagement(force = true)
        loadProfile()
        shop.load(pk, force = true)
        loadExtras(pk, force = true)
        viewModelScope.launch {
            // Done once the first page is in, or after a few seconds regardless.
            withTimeoutOrNull(8_000) { _isLoading.first { !it } }
            refreshing = false
        }
    }

    /**
     * The page went off screen (another page on top, or the app in the
     * background): its sockets close. A phone that sleeps with them open
     * lets them die, and they could sit in a slow retry for minutes after
     * the page came back. iOS ProfileFeedLoader.stop() on disappear.
     */
    fun pauseStream() {
        if (stream == null) return
        keepPage()
        closeStream()
    }

    /**
     * The page is on screen again: the same stream opens fresh, in place.
     * What came out while it was away arrives with the opening page, and
     * new posts after that arrive live, so nothing needs pulling. iOS
     * ProfileFeedLoader.start() on appear.
     */
    fun resumeStream() {
        val pk = _pubkey.value
        if (pk.isEmpty() || stream != null) return
        startStream(pk)
    }

    /** Bumped by each load so an earlier load's fallback can't end a later one. */
    private var loadToken = 0

    private fun loadProfile() {
        val pk = _pubkey.value
        if (pk.isEmpty()) return
        openMark.set(pk)

        viewModelScope.launch {
            _isLoading.value = true
            val own = pk == configStore.activeAccountHexPubkey.value
            _isOwnProfile.value = own
            _isFollowing.value = feedService.isFollowing(pk)

            // Own following count is known instantly from our contact list.
            if (own) {
                synchronized(this@ProfileViewModel) {
                    contactCount = feedService.followedPubkeys.value.count { it != pk }
                    relabelFollowCounts()
                }
                // Your relay's ledger: the exact in-web count, and a stand-in
                // for Vertex like a relay COUNT.
                launch {
                    val ledger = followSources.own(pk)
                    // An empty ledger (a fresh install) knows nobody yet, so
                    // the relay sample counts instead.
                    if (ledger != null && ledger.all > 0) synchronized(this@ProfileViewModel) {
                        if (_pubkey.value == pk) {
                            ownLedgerLoaded = true
                            inWebFollowers = ledger.inWeb
                            raiseFollowerCount(ledger.all)
                        }
                    }
                }
            }
            countFollowersInWeb(pk)
            fetchFollowCounts(pk)

            // Fetch metadata if missing: the indexes now, the pool as a retry.
            nostrService.fetchOpenedProfile(pk)
            if (nostrService.profiles.value[pk] == null) {
                nostrService.fetchMissingProfiles(listOf(pk))
            }

            retriedEmpty = false
            listMissingFor = null
            startStream(pk)
            // Their first page from the last visit, kept on disk (fix 2).
            launch(Dispatchers.IO) { pageCache.load(nostrService.activeHexPubkey, pk).takeIf { it.isNotEmpty() && _pubkey.value == pk }?.let { mergeNotes(it, kept = true) } }

            // Fallback: stop the spinner even if no EOSE arrives (relay list
            // wait + EOSE wait, twice with the retry) — unless a later load
            // (a refresh) has started since.
            val token = ++loadToken
            launch {
                delay(FIRST_LOAD_CAP_MS)
                if (_pubkey.value == pk && token == loadToken) _isLoading.value = false
            }
        }
    }

    /** Vertex's two numbers, and relay COUNTs for when it is off or silent (see [FollowCounts]). */
    private fun fetchFollowCounts(pk: String) {
        followCountsJob?.cancel()
        followCountsJob = viewModelScope.launch {
            followSources.sources(
                pk,
                onVertex = { v -> synchronized(this@ProfileViewModel) { if (_pubkey.value == pk) { vertexCounts = v; relabelFollowCounts() } } },
                onCount = { n -> synchronized(this@ProfileViewModel) { if (_pubkey.value == pk) raiseFollowerCount(n) } },
            )
        }
    }

    /**
     * Someone else's followers in your web, recounted as followers arrive
     * and when your web loads or changes. Your own come from the ledger.
     */
    private fun countFollowersInWeb(pk: String) {
        inWebJob?.cancel()
        inWebJob = viewModelScope.launch {
            linkedFollowers = followSources.linked(pk)
            feedService.webTrustSet.collect { web -> countedWeb = web; synchronized(this@ProfileViewModel) { recountInWeb(pk) } }
        }
    }

    /** Callers hold the lock. */
    private fun recountInWeb(pk: String) {
        if (_pubkey.value != pk || ownLedgerLoaded) return
        inWebFollowers = followSources.inWeb(linkedFollowers, followerPubkeys, countedWeb)
        relabelFollowCounts()
    }

    /** Callers hold the lock. */
    private fun raiseFollowerCount(n: Int) {
        countedFollowers = maxOf(countedFollowers ?: 0, n)
        relabelFollowCounts()
    }

    /** Callers hold the lock. */
    private fun relabelFollowCounts() {
        val seen = followerPubkeys.size.takeIf { it > 0 }
        val counted = listOfNotNull(countedFollowers, seen).maxOrNull()
        _followCounts.value = FollowCounts.of(followSources.vertexOn, vertexCounts, contactCount, counted, inWebFollowers, ownLedgerLoaded)
    }

    private fun startStream(pk: String) {
        val engine = engineRunning() // lane D-L: the engine fetches their notes; the stream adds /feed
        val urls = if (engine) nostrService.engineProfileRelayUrls(pk) else nostrService.profileRelayUrls(pk)
        val s = if (engine) nostrService.ProfileStream(pk, urls) else nostrService.profileStream(pk)
        s.onNote = { note -> addNote(note) }
        s.onTagged = { note -> if (_pubkey.value == pk) addTagged(note) }
        s.onContacts = { following, followsMe ->
            if (!_isOwnProfile.value) synchronized(this@ProfileViewModel) {
                if (_pubkey.value == pk) { contactCount = following; relabelFollowCounts() }
            }
            _followsMe.value = followsMe
        }
        s.onFollower = { followerPk ->
            // Followers seen: counted in your web, and a floor for the relay-count stand-in.
            synchronized(this@ProfileViewModel) {
                if (_pubkey.value == pk && followerPubkeys.add(followerPk)) {
                    if (ownLedgerLoaded) relabelFollowCounts() else recountInWeb(pk)
                }
            }
        }
        val load = ProfileFirstLoad().also { firstLoad = it }
        s.onSeen = { relayUrl, createdAt, isTagged ->
            // Their own posts that name them fill a Tagged page too.
            if (stream === s) {
                if (isTagged || taggedList.isAsking(relayUrl)) taggedList.seen(relayUrl, createdAt)
                if (!isTagged) ownList.seen(relayUrl, createdAt)
            }
        }
        val ended = java.util.concurrent.ConcurrentHashMap.newKeySet<Pair<String, String>>() // their stand-in EOSE is no answer
        fun over(sent: Boolean) = { subId: String, relayUrl: String -> if (stream === s) { ended.add(subId to relayUrl); pageOf(subId)?.missed(relayUrl, sent); pager.relaySpoke() } }
        s.onOlderMissed = over(sent = true); s.onOlderUnsent = over(sent = false)
        s.onEose = { subId, relayUrl ->
            if (stream === s) {
                // The first page is over once their own relays answered, not on
                // the vault's instant empty EOSE (see ProfileFirstLoad).
                if (subId.startsWith("profile-")) {
                    ownList.openingAnswered(relayUrl); taggedList.openingAnswered(relayUrl, others = selfTagged.size)
                    settleFirstLoad(pk, load) { it.onEose(relayUrl) }
                } else if (!ended.remove(subId to relayUrl)) pageOf(subId)?.answered(relayUrl)
                pager.relaySpoke()
            }
        }
        s.onRelayFailed = { relayUrl, sent ->
            if (stream === s) {
                ownList.openingFailed(relayUrl, sent); taggedList.openingFailed(relayUrl, sent); pager.relaySpoke()
                settleFirstLoad(pk, load) { it.onFailed(relayUrl) }
            }
        }
        val first = ownList.start()
        taggedList.start()
        // In the lists before anyone answers: a few posts from one relay would else count as everything.
        if (engine && first) ownList.waitsFor(ProfileRelayCursors.ENGINE) else if (!engine) waitForOutbox()
        opens(urls)
        // Back on the page: every relay read before, and those only the engine pages, for new posts (iOS joinEngineRelays).
        val more = if (first) emptyList() else ownList.known().also(::opens) + ownList.engineOnly().onEach { ownList.opensForNew(it); taggedList.opensForNew(it) }
        // Seed instantly from cached feed notes (iOS parity). Merged: what is here already stays.
        mergeNotes(feedService.notes.value.filter { ProfileWebRules.belongsTo(it, pk) })
        stream = s
        _streamOpen.value = true
        pager.open(pk, { isTagged, untilFor -> if (isTagged) s.loadOlderTagged(untilFor) else s.loadOlder(untilFor) }, asksEngine = engine && first) { res ->
            if (res == null) { waitForOutbox(); ownList.forget(ProfileRelayCursors.ENGINE); askOutboxWhenKnown(pk, s, load) }
            else {
                if (pk in res.unreached) askAlso(s, ProfileFirstLoad.FALLBACK_RELAYS)
                finishFirstLoad(pk, load)
            }
        }
        s.start(); if (more.isNotEmpty()) s.addRelays(more)
        if (!engine) askOutboxWhenKnown(pk, s, load)
        // Back on the page: the engine's scroll goes on from where it was.
        else if (!first) settleFirstLoad(pk, load) { it.outboxKnown(urls.filterNot(::isOwnRelay)) }
    }

    /** Which list an older page's subscription is for. */
    private fun pageOf(subId: String): ProfileTimeline? = when {
        subId.startsWith("older-tagged-") -> taggedList
        subId.startsWith("older-") -> ownList
        else -> null
    }

    /** This phone's own relay or its /feed. */
    private fun isOwnRelay(url: String): Boolean {
        val config = configStore.config.value
        return LookupSocketPool.relayKey(url) in listOfNotNull(config.nostrURL, config.localRelayURL("feed")).map(LookupSocketPool::relayKey)
    }

    private fun opens(urls: List<String>) = urls.forEach { val own = isOwnRelay(it); ownList.opens(it, own); taggedList.opens(it, own) }

    /** Relays found later join the open stream. */
    private fun askAlso(s: NostrService.ProfileStream, urls: List<String>) { opens(urls); s.addRelays(urls) }

    /** Until their relay list is found or given up on, relays that hold everything may still be missing. */
    private fun waitForOutbox() { ownList.waitsFor(ProfileRelayCursors.OUTBOX); taggedList.waitsFor(ProfileRelayCursors.OUTBOX) }
    private fun outboxSettled() { ownList.forget(ProfileRelayCursors.OUTBOX); taggedList.forget(ProfileRelayCursors.OUTBOX); pager.relaySpoke() }

    private inner class EnginePages : ProfilePager.Engine {
        override val isRunning get() = engineRunning()
        override suspend fun load(pubkey: String, until: Long) = loadProfileFromEngine(pubkey, until)
        override fun show(res: LoadResult) = res.events.mapNotNull { it.toFeedNote() }.forEach(::addNote)
    }

    /** Only posts known to have no gap between them are kept: the next visit trusts that. */
    private fun keepPage() {
        val pk = _pubkey.value
        if (pk.isNotEmpty()) pageCache.saveLater(nostrService.activeHexPubkey, pk, feedService.withoutDeletedNotes(ownList.wholeNotes()))
    }

    /** The first load in progress; null once it is over. */
    @Volatile private var firstLoad: ProfileFirstLoad? = null
    /** The pubkey whose relay list was looked for and not found. */
    @Volatile private var listMissingFor: String? = null
    /** Set once an empty first load has been asked again. */
    @Volatile private var retriedEmpty = false

    /** Applies [step] to [load] and ends the first load if that finished it. */
    private fun settleFirstLoad(pk: String, load: ProfileFirstLoad, step: (ProfileFirstLoad) -> Unit) {
        val (done, graceMs) = synchronized(load) { step(load); load.isDone() to load.graceTimerMs() }
        if (done) finishFirstLoad(pk, load)
        else if (graceMs != null) viewModelScope.launch { delay(graceMs); settleFirstLoad(pk, load) {} }
    }

    /**
     * Their relays answered (or ran out of time). Nothing at all → ask once
     * more on a fresh stream, which now includes the outbox it found.
     */
    private fun finishFirstLoad(pk: String, load: ProfileFirstLoad) {
        synchronized(this) {
            if (firstLoad !== load || _pubkey.value != pk) return
            firstLoad = null
        }
        if (ownList.isEmpty && !retriedEmpty) {
            retriedEmpty = true
            closeStream()
            startStream(pk)
            return
        }
        _isLoading.value = false
    }

    /**
     * Their own write relays hold their posts. Cached: ask them all now.
     * Someone far out in the web of trust has no relay list cached, so fetch
     * their kind 10002 and open the same REQ there when it arrives. None in
     * [ProfileFirstLoad.LIST_WAIT_MS]: ask the fallback relays, and still add
     * the outbox if it turns up late.
     */
    private fun askOutboxWhenKnown(pk: String, s: NostrService.ProfileStream, load: ProfileFirstLoad) {
        val listed = { nostrService.outboxRelays.mapNotNull { it[pk]?.firstDistinctRelays()?.takeIf(List<String>::isNotEmpty) } }
        viewModelScope.launch {
            val cached = nostrService.outboxRelays.value[pk].orEmpty().firstDistinctRelays()
            val outbox = cached.ifEmpty {
                // The fallback relays beside the lookup, not 6 s after it; a retry skips a list known missing.
                askAlso(s, ProfileFirstLoad.FALLBACK_RELAYS)
                if (listMissingFor == pk) emptyList()
                else awaitProfileOutbox(listed(), { nostrService.lookupRelayList(pk) }, { nostrService.outboxRelays.value[pk].orEmpty().firstDistinctRelays() })
            }
            if (outbox.isEmpty()) listMissingFor = pk
            if (stream !== s) return@launch
            if (outbox.isNotEmpty()) {
                // profileRelayUrls caps the list, so a cached third outbox may not be open yet.
                askAlso(s, outbox)
                outboxSettled()
                settleFirstLoad(pk, load) { it.outboxKnown(outbox) }
            } else {
                askAlso(s, ProfileFirstLoad.FALLBACK_RELAYS)
                outboxSettled()
                settleFirstLoad(pk, load) { it.noOutbox() }
                launch {
                    val late = withTimeoutOrNull(OUTBOX_WAIT_MS) { listed().first() } ?: return@launch
                    if (stream === s) askAlso(s, late)
                }
            }
            delay(ProfileFirstLoad.EOSE_WAIT_MS)
            finishFirstLoad(pk, load)
        }
    }

    private fun addNote(note: FeedNote) {
        // Authored by this user OR reposted by this user (a kind-6 repost resolves
        // to pubkey = original author, repostedBy = this profile).
        val isOwnRepost = note.repostedBy == _pubkey.value
        if (!ProfileWebRules.belongsTo(note, _pubkey.value)) return
        if (note.kind == 6 || note.tags.any { it.size >= 2 && it[0] == "p" && it[1] == _pubkey.value }) selfTagged.add(note.id)
        if (!ownList.add(listOf(note))) return
        // Reposts show the ORIGINAL author — fetch their metadata if missing.
        if (isOwnRepost && nostrService.profiles.value[note.pubkey] == null) {
            nostrService.fetchMissingProfiles(listOf(note.pubkey))
        }
        feedService.cacheNote(note)
    }

    /** [kept]: from the last visit, whose posts had no gap between them. A deleted post stays gone. */
    private fun mergeNotes(notes: List<FeedNote>, kept: Boolean = false) {
        ownList.add(notes.filter { !feedService.hidesDeleted(it) }, kept)
    }

    private fun addTagged(note: FeedNote) {
        if (!taggedList.add(listOf(note))) return
        if (nostrService.profiles.value[note.pubkey] == null) {
            nostrService.fetchMissingProfiles(listOf(note.pubkey))
        }
        feedService.cacheNote(note)
    }

    /** Automatic pages already spent on each empty tab (see [autoPageEmptyTab]). */
    private val emptyTabPaging = ProfileEmptyTabPaging()

    /** More may be older in the tab on screen. */
    val canPageOlder: StateFlow<Boolean> = combine(_streamOpen, hasMoreNotes, hasMoreTagged, _selectedSection) { open, notes, tagged, section ->
        open && section.isNoteList && if (section == ProfileSection.TAGGED) tagged else notes
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), false)

    /** What the end of the tab on screen shows, and a number that moves with every page. */
    val listEnd: StateFlow<Pair<ProfileListEnd, Int>> = combine(pager.ends, hasMoreNotes, hasMoreTagged, _selectedSection) { ends, _, _, section ->
        pager.endOf(section) to ends.turn
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), ProfileListEnd.LOADING to 0)

    /** How many posts [section] shows. */
    private fun visibleCount(section: ProfileSection): Int = sectionNotes(
        section, profileNotes.value,
        if (section == ProfileSection.TAGGED) allowedTagged(taggedNotes.value, taggedWeb, feedService.blockedHexForActiveAccount()) else emptyList(),
    ).size

    /** The page is scrolled to its top. */
    fun setReaderAtTop(atTop: Boolean) { ownList.readerAtTop = atTop; taggedList.readerAtTop = atTop }

    /**
     * An empty tab is on screen with nothing in flight: page back for it, up
     * to [ProfileEmptyTabPaging.AUTO_PAGE_CAP] pages (iOS autoPageEmptyTab).
     */
    fun autoPageEmptyTab(section: ProfileSection) {
        val end = pager.endOf(section)
        if (end == ProfileListEnd.NO_ANSWER) return // the tab offers Try again
        if (emptyTabPaging.claim(section, visibleCount(section) == 0, stream != null && end != ProfileListEnd.END, end == ProfileListEnd.LOADING)) loadOlder(section)
    }

    /** The end of [section]'s list came on screen: its next page of older posts. Then Try again, or Look further back. */
    fun loadOlder(section: ProfileSection = _selectedSection.value) = pager.loadOlder(section)
    fun retryOlder(section: ProfileSection = _selectedSection.value) = pager.retry(section)

    fun setSection(section: ProfileSection) {
        _selectedSection.value = section
        pager.tabChosen(section)
    }

    fun toggleFollow() {
        val pk = _pubkey.value
        if (pk.isEmpty()) return
        viewModelScope.launch {
            if (_isFollowing.value) feedService.unfollowPubkey(pk) else feedService.followPubkey(pk)
        }
    }

    fun toggleBlock() {
        val pk = _pubkey.value
        if (pk.isEmpty()) return
        if (_isBlocked.value) feedService.unblockUser(pk) else feedService.blockUser(pk)
    }

    /** ··· › Private block: blocked in the mute list's encrypted part only (Nuclear unfollow spec). */
    fun blockPrivately() {
        val npub = nostrService.hexToNpub(_pubkey.value) ?: return
        // Nothing is kept locally, so leaving the profile mid-publish must not cancel it.
        viewModelScope.launch {
            kotlinx.coroutines.withContext(kotlinx.coroutines.NonCancellable) {
                nostrService.blockPrivately(configStore, npub, onRefused = { notificationManager.showError(it) })
                    ?.let { notificationManager.showError(it) }
            }
        }
    }

    /**
     * Who a Media grid tile's Report Media / Block User act on: the note's
     * author, unless that is you (iOS `MediaGridItem` hides them for your own).
     */
    fun mediaModerationTarget(author: String): String? =
        com.nostrvault.ui.screens.mediaModerationTarget(author, nostrService.ownerHexPubkey, nostrService.activeHexPubkey)

    // ── Media grid long-press (iOS MediaGridItem's menu) ──

    private val _mediaBusyUrl = MutableStateFlow<String?>(null)
    /** The tile being saved or mirrored from its menu right now, or null. */
    val mediaBusyUrl: StateFlow<String?> = _mediaBusyUrl.asStateFlow()

    /** Each Blossom server's answer per blob, so Mirror to Blossom shows once known. */
    val mirrorPresence = blossomService.mirrorPresence

    /** The menu a tile's long-press opens, given what is known about [url] now. */
    fun mediaMenu(url: String, author: String, presence: Map<String, Map<String, com.nostrvault.service.BlobPresence>>): List<ProfileMediaAction> {
        val sha = blossomHashOf(url)
        val inVault = sha != null && mediaCacheService.isInLocalBlossom(sha)
        return profileMediaMenu(
            url = url,
            inVault = inVault,
            needsMirror = inVault && sha != null && blossomService.backupSummary(sha, presence)?.needsMirror == true,
            is404 = mediaCacheService.isKnown404(url),
            moderationTarget = mediaModerationTarget(author),
            // iOS ProfileView.mediaGrid: your own files, and only a Blossom
            // file (named by its hash) can be deleted.
            // Not on your profile opened from a note (iOS canDeleteMedia).
            canDelete = sha != null && tabReveal.opensAsTab.value && _isOwnProfile.value && isOwnNote(author),
        )
    }

    /** Asks the Blossom servers about [url]'s blob once, so the menu can offer a mirror. */
    suspend fun checkMediaBackup(url: String) {
        val sha = blossomHashOf(url) ?: return
        if (mediaCacheService.isInLocalBlossom(sha)) blossomService.checkMirrorPresence(sha)
    }

    fun toggleMedia404(url: String) {
        if (mediaCacheService.isKnown404(url)) mediaCacheService.unmarkNotFound(url) else mediaCacheService.markNotFound(url)
    }

    fun saveMediaToPhotos(url: String) {
        viewModelScope.launch {
            val result = mediaSaveService.saveToGallery(url, com.nostrvault.service.MediaSaveService.mimeTypeForExtension(url))
            if (result.isSuccess) notificationManager.showToast("Saved to gallery") else notificationManager.showError("Couldn't save to gallery")
        }
    }

    /**
     * Stores the file in the vault on this phone, then uploads it to any
     * Blossom server that lacks it. Port of iOS `MediaBackupActions.saveToVault`.
     */
    fun saveMediaToVault(url: String) {
        if (_mediaBusyUrl.value != null) return
        viewModelScope.launch {
            _mediaBusyUrl.value = url
            try {
                val saved = blossomService.mirrorUrlToLocal(url)
                if (saved == null) {
                    notificationManager.showError("Could not save to your vault")
                    return@launch
                }
                val backedUp = configStore.config.value.activeBlossomMirrors.isNotEmpty() &&
                    pushMissing(saved).let { it == null || it is com.nostrvault.service.BlossomService.MirrorPushResult.AllAccepted }
                notificationManager.showToast(if (backedUp) "Saved to your vault and your media servers" else "Saved to your vault on this phone")
            } finally {
                _mediaBusyUrl.value = null
            }
        }
    }

    /** Uploads a file already on this phone to the servers that lack it (iOS `mirrorMissing`). */
    fun mirrorMediaToBlossom(url: String) {
        val sha = blossomHashOf(url) ?: return
        if (_mediaBusyUrl.value != null) return
        viewModelScope.launch {
            _mediaBusyUrl.value = url
            try {
                // The same lines and tones as the gallery (MediaGalleryViewModel.mirrorMissing).
                when (val result = pushMissing(sha)) {
                    null -> notificationManager.showToast("Already on all your media servers")
                    is com.nostrvault.service.BlossomService.MirrorPushResult.AllAccepted -> notificationManager.showToast(result.message)
                    is com.nostrvault.service.BlossomService.MirrorPushResult.Partial ->
                        notificationManager.showError(result.message, com.nostrvault.ui.notification.ErrorStyle.WARNING)
                    else -> notificationManager.showError(result.message)
                }
            } finally {
                _mediaBusyUrl.value = null
            }
        }
    }

    /** Null when every server already had it; otherwise the push result. Re-checks after. */
    private suspend fun pushMissing(sha256: String): com.nostrvault.service.BlossomService.MirrorPushResult? {
        blossomService.checkMirrorPresence(sha256, force = true)
        val summary = blossomService.backupSummary(sha256)
        if (summary != null && !summary.needsMirror) return null
        val result = blossomService.pushLocalToMirrors(sha256, only = summary?.missing)
        blossomService.checkMirrorPresence(sha256, force = true)
        return result
    }

    fun reportAuthor(pubkey: String, reason: String, description: String) {
        nostrService.reportUser(pubkey, reason, description.ifBlank { null })
    }

    /** Blocks [pubkey]; the header's Blocked state follows the block list. */
    fun blockAuthor(pubkey: String) {
        feedService.blockUser(pubkey)
    }

    /** A zap can be sent: an NWC wallet, zap buttons on and a signer. */
    val canZapFromWallet: Boolean get() = walletStatus.current().canZap

    /** The profile's zap address: lud16 when set, else lud06 ([ZapAddress]). */
    val lightningAddress: String? get() = com.nostrvault.service.ZapAddress.of(profile.value)

    val website: String? get() = profile.value?.website?.takeIf { it.isNotBlank() }

    /** npub (bech32) for the copy row; null if encoding fails. */
    val npub: String? get() = nostrService.hexToNpub(_pubkey.value)
    fun npubOf(hex: String): String? = nostrService.hexToNpub(hex)

    /** Zap this profile: [amount] sats, the default unless chosen in the custom sheet. */
    fun zap(amount: Int = defaultZapSats, comment: String = "") {
        val pk = _pubkey.value
        if (pk.isEmpty()) return
        viewModelScope.launch {
            // A profile zap has no note: an empty id leaves out the `e` tag,
            // so the request carries only `p` (NIP-57) instead of naming the
            // pubkey as an event id.
            // The zap pill reports the result (docs/pills.md).
            notificationManager.zapping(com.nostrvault.ui.screens.feed.zapRecipientName(nostrService.profiles.value, pk), amount) {
                zapSendService.zapNote(noteId = "", notePubkey = pk, amountSats = amount, message = comment)
            }.onSuccess { _zapBursts.tryEmit(Unit) }
        }
    }

    /** Zap a post: tap sends the default, the held bolt's sheet its own amount. The zap pill reports the result. */
    fun zapNote(noteId: String, notePubkey: String, amountSats: Int = defaultZapSats, comment: String = "") {
        val amount = amountSats.coerceAtLeast(1)
        viewModelScope.launch {
            notificationManager.zapping(com.nostrvault.ui.screens.feed.zapRecipientName(nostrService.profiles.value, notePubkey), amount) {
                zapSendService.zapNote(noteId, notePubkey, amount, message = comment)
            }.onSuccess { ZapFlight.launch(noteId) }
        }
    }

    /** Your own notes have no trust path, so they get no Web of Trust button. */
    fun isOwnNote(pubkey: String): Boolean = pubkey == nostrService.activeHexPubkey

    /** The wallet belongs to the Vault's owner account; another account's profile has no ⚡ button (iOS). */
    fun isOwnerAccount(pubkey: String): Boolean = pubkey == nostrService.ownerHexPubkey

    /** The avatar quick menu: Follow/Unfollow and Block (iOS FeedView avatar toolbar). */
    val avatarMenu = com.nostrvault.ui.components.avatarMenuActions(feedService, ::isOwnNote)

    fun likeNote(noteId: String) {
        viewModelScope.launch { feedService.likeNote(noteId) }
    }

    /** After the send-delay countdown, so the banner can undo it. */
    fun repostNote(noteId: String) = pendingPostManager.startRepost(noteId, feedService)

    fun profileFor(pubkey: String): FeedProfile? = profiles.value[pubkey]
    fun statsFor(noteId: String): NoteStats? = noteStats.value[noteId]
    fun isLiked(noteId: String): Boolean = likedEventIds.value.contains(noteId)
    fun isReposted(noteId: String): Boolean = repostedEventIds.value.contains(noteId)

    // ── Quoted note resolution (embedded nostr:note1/nevent1 previews) ──

    val quotedNotesCache: StateFlow<Map<String, FeedNote>> = feedService.quotedNotes

    fun quotedNoteFor(identifier: String): FeedNote? = feedService.quotedNoteFor(identifier)

    override fun onCleared() {
        super.onCleared()
        openMark.clear()
        keepPage()
        stream?.close()
        stream = null
    }
}
