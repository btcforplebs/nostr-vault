package com.nostrvault.ui.screens

import com.nostrvault.ui.components.ZapFlight
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.muteRulesForActiveAccount
import com.nostrvault.data.model.BareNostrRefs
import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.GlobalSearchResults
import com.nostrvault.data.model.PeopleSearchRank
import com.nostrvault.data.model.QuoteRef
import com.nostrvault.data.model.SearchFilter
import com.nostrvault.data.model.SearchSourceState
import com.nostrvault.data.model.SearchTermMatcher
import com.nostrvault.service.GlobalSearchSession
import com.nostrvault.service.FeedService
import com.nostrvault.service.OpenedNoteAuthors
import com.nostrvault.service.NostrService
import com.nostrvault.service.ownSearchPubkeys
import com.nostrvault.service.ZapSendService
import com.nostrvault.data.model.NoteStats
import com.nostrvault.ui.theme.*
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.flow.map
import com.nostrvault.service.SearchInstantLocal
import com.nostrvault.service.plannedSearchSources
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import javax.inject.Inject

/**
 * Search screen. Always Global: the phone's own store, the Mac relay and the
 * NIP-50 search relays at once, streamed in as each source answers (see
 * [GlobalSearchSession]). The who/when [SearchFilter] narrows what is shown on
 * the device and never re-runs the search (iOS #642). The relay-only search
 * lives in the Vault now.
 */

enum class SearchResultFilter(val displayName: String) {
    ALL("All"),
    USERS("Users"),
    NOTES("Notes"),
    HASHTAGS("Hashtags"),
    LINKS("Links"),
}

@HiltViewModel
class SearchViewModel @Inject constructor(
    private val nostrService: NostrService,
    private val configStore: ConfigStore,
    private val feedService: FeedService,
    private val pendingPostManager: com.nostrvault.service.PendingPostManager,
    private val zapSendService: ZapSendService,
    private val notificationManager: com.nostrvault.ui.notification.NotificationManager,
) : ViewModel() {

    companion object {
        private const val TRENDING_THROTTLE_MS = 5_000L
        private const val MAX_TRENDING = 8
        private const val MAX_RECENT = 8
        private const val NOTE_FETCH_TIMEOUT_MS = 8_000L
        /** Same wait as iOS SearchView before a typed query searches. */
        private const val SEARCH_DEBOUNCE_MS = 300L
        private const val CIRCLE_TTL_MS = 10_000L
    }

    sealed class DirectLookupResult {
        data class NavigateToNote(val noteId: String) : DirectLookupResult()
        data class NavigateToProfile(val pubkey: String) : DirectLookupResult()
        /** A pasted naddr1: an article or other addressable event, by its bech32. */
        data class NavigateToAddress(val naddr: String) : DirectLookupResult()
    }

    private val _query = MutableStateFlow("")
    val query = _query.asStateFlow()

    /** What the list shows. The last query's page stays up until the new one's is ready, so typing never blanks it. */
    private val _page = MutableStateFlow(SearchPage())
    internal val page = _page.asStateFlow()

    /** The "N from outside your web" fold. [tapped]: you opened or closed it, rather than an exact name in it. */
    data class Fold(val open: Boolean = false, val tapped: Boolean = false)

    /** Closed again for each new query. */
    private val _fold = MutableStateFlow(Fold())
    val fold = _fold.asStateFlow()
    /** The query the fold last opened itself for, so a fold you closed stays closed while it streams. */
    private var outsideAutoOpenedFor = ""

    private val _isSearching = MutableStateFlow(false)
    val isSearching = _isSearching.asStateFlow()

    private val _resultFilter = MutableStateFlow(SearchResultFilter.ALL)
    val resultFilter = _resultFilter.asStateFlow()

    /** Who and when: applied on the device to what the search returned. */
    private val _filter = MutableStateFlow(SearchFilter.ALL)
    val filter = _filter.asStateFlow()

    /** Per-source status for the running (or last) search: phone, Mac relay, each search relay. */
    private val _sources = MutableStateFlow<List<SearchSourceState>>(emptyList())
    val sources = _sources.asStateFlow()

    private var session: GlobalSearchSession? = null
    /** What the sources returned so far, before blocks and filters, and whether they are all done. */
    private var streamed = GlobalSearchResults()
    private var streamDone = false
    /** What this device had in memory for the query ([SearchInstantLocal]). */
    private var instant = GlobalSearchResults()
    private var sessionJob: Job? = null
    /** Who is how close, for ranking; made off the main thread and reused between keys ([circleNow]). */
    @Volatile private var circle: Pair<Any, PeopleSearchRank.Circle>? = null
    /** Asks for the page to be built again; one waiting request is enough. */
    private var renders = Channel<Unit>(Channel.CONFLATED)
    private var renderJob: Job? = null
    /** Authors whose profile has already been requested for this search. */
    private val requestedAuthors = HashSet<String>()
    /** The WoT page's search leaves out notes by the device's own accounts ([SearchOwnNotesFilter]). */
    private var hidesOwnNotes = false

    /** For the WoT page: from now on, no notes written by an account on this device. */
    fun hideOwnNotes() {
        if (hidesOwnNotes) return
        hidesOwnNotes = true
        render()
    }

    val profiles = nostrService.profiles

    // ── Engagement ────────────────────────────────────────────────────────
    //
    // A search result is a note. It was drawing a note's action row and
    // publishing nothing, because this screen passed no handlers; the row now
    // hides what it has no handler for, so without these it drew no row at
    // all. Same services the feed and the profile timeline act through, so a
    // like from search is the same event as a like from the feed, and the
    // liked/reposted sets are the one shared source — a note liked here shows
    // liked there without a round trip.
    val likedEventIds = feedService.likedEventIds
    val repostedEventIds = feedService.repostedEventIds
    val noteStats = feedService.noteStats

    /** Transient user-facing message (zap result). */

    /** Your own notes have no trust path, so they get no Web of Trust button. */
    fun isOwnNote(pubkey: String): Boolean = pubkey == nostrService.activeHexPubkey

    /** The avatar quick menu: Follow/Unfollow and Block (iOS FeedView avatar toolbar). */
    val avatarMenu = com.nostrvault.ui.components.avatarMenuActions(feedService, ::isOwnNote)

    fun likeNote(noteId: String) {
        viewModelScope.launch { feedService.likeNote(noteId) }
    }

    /** After the send-delay countdown, so the banner can undo it. */
    fun repostNote(noteId: String) = pendingPostManager.startRepost(noteId, feedService)

    /** The Wallet default, same figure the feed and profile use (never under 1 sat). */
    val defaultZapSats: Int get() = com.nostrvault.ui.components.quickZapSats(configStore.config.value.defaultZapAmount)

    /** Tap on the bolt zaps [defaultZapSats]; the held bolt's sheet passes its amount and comment. */
    fun zapNote(noteId: String, notePubkey: String, amount: Int = defaultZapSats, comment: String = "") {
        val sats = amount.coerceAtLeast(1)
        viewModelScope.launch {
            // The zap pill reports the result (docs/pills.md).
            notificationManager.zapping(com.nostrvault.ui.screens.feed.zapRecipientName(nostrService.profiles.value, notePubkey), sats) {
                zapSendService.zapNote(noteId, notePubkey, sats, message = comment)
            }.onSuccess { ZapFlight.launch(noteId) }
        }
    }

    /**
     * Counts for a search result, when we have them.
     *
     * [FeedService.noteStats] is populated from the feed subscription, so this
     * is non-null exactly when the result is also a note the feed has seen.
     * Nothing here opens a second subscription to count reactions for results
     * that are not — that is the same level [NoteDetailScreen] settles for, and
     * a per-result engagement query on every keystroke's worth of results is
     * not a trade this screen should make silently.
     */
    fun statsFor(noteId: String): NoteStats? = noteStats.value[noteId]
    fun isLiked(noteId: String): Boolean = likedEventIds.value.contains(noteId)
    fun isReposted(noteId: String): Boolean = repostedEventIds.value.contains(noteId)

    // Discovery state
    private val _recentSearches = MutableStateFlow<List<String>>(emptyList())
    val recentSearches = _recentSearches.asStateFlow()

    private val _trendingHashtags = MutableStateFlow<List<String>>(emptyList())
    val trendingHashtags = _trendingHashtags.asStateFlow()

    // Bech32 direct lookup
    private val _directLookup = MutableSharedFlow<DirectLookupResult>(extraBufferCapacity = 1)
    val directLookup = _directLookup.asSharedFlow()

    private val _pendingNoteId = MutableStateFlow<String?>(null)
    /** A pasted note1/nevent1 being fetched: the spinner says "Looking up note..." (iOS). */
    val pendingNoteId = _pendingNoteId.asStateFlow()

    private var searchJob: Job? = null
    private var lastDiscoveryRefresh = 0L

    init {
        _recentSearches.value = configStore.config.value.recentSearches
        refreshDiscovery(force = true)

        // Blocking someone from a result (or unblocking) re-applies at once.
        viewModelScope.launch {
            configStore.config
                .map { it.blockedForActiveAccount() }
                .distinctUntilChanged()
                .drop(1)
                .collect { render() }
        }

        // Refresh discovery when feed notes change (throttled)
        viewModelScope.launch {
            feedService.notes.collect { refreshDiscovery() }
        }

        // Watch for pending note resolution in parentNotesCache
        viewModelScope.launch {
            feedService.parentNotesCache.collect { cache ->
                val pending = _pendingNoteId.value ?: return@collect
                if (cache.containsKey(pending)) {
                    _pendingNoteId.value = null
                    _isSearching.value = false
                    _directLookup.tryEmit(DirectLookupResult.NavigateToNote(pending))
                }
            }
        }

        // Also check feed notes for pending resolution
        viewModelScope.launch {
            feedService.notes.collect { notes ->
                val pending = _pendingNoteId.value ?: return@collect
                if (notes.any { it.id == pending }) {
                    _pendingNoteId.value = null
                    _isSearching.value = false
                    _directLookup.tryEmit(DirectLookupResult.NavigateToNote(pending))
                }
            }
        }
    }

    fun setQuery(text: String) {
        _query.value = text
        _fold.value = Fold()
        searchJob?.cancel()
        stopSession()

        // A pasted note, article or profile reference opens it — `nostr:` or
        // bare, note1/nevent1/naddr1/npub1/nprofile1, an optional `@` (iOS
        // #1250). One that does not decode searches as text.
        when (val target = BareNostrRefs.pastedTarget(text)) {
            is BareNostrRefs.Target.Note -> {
                val eventId = target.id
                if (feedService.findNote(eventId) != null) {
                    _pendingNoteId.value = null
                    _directLookup.tryEmit(DirectLookupResult.NavigateToNote(eventId))
                } else {
                    _pendingNoteId.value = eventId
                    _isSearching.value = true
                    _page.value = SearchPage(query = text.trim())
                    // A pasted nevent's author: the lookup asks their relays on a miss.
                    OpenedNoteAuthors.rememberNevent(text)
                    feedService.fetchMissingNote(eventId)
                    // Timeout for pending fetch
                    viewModelScope.launch {
                        delay(NOTE_FETCH_TIMEOUT_MS)
                        if (_pendingNoteId.value == eventId) {
                            _pendingNoteId.value = null
                            _isSearching.value = false
                        }
                    }
                }
                return
            }
            is BareNostrRefs.Target.Address -> if (QuoteRef.isLinkableKind(target.coordinate.kind)) {
                _pendingNoteId.value = null
                _isSearching.value = false
                _directLookup.tryEmit(DirectLookupResult.NavigateToAddress(target.naddr))
                return
            }
            is BareNostrRefs.Target.Profile -> {
                _pendingNoteId.value = null
                val profile = profiles.value[target.pubkey] ?: FeedProfile(pubkey = target.pubkey)
                _page.value = SearchPage(query = text.trim(), inside = GlobalSearchResults(profiles = listOf(profile)), foundAnything = true)
                _isSearching.value = false
                _directLookup.tryEmit(DirectLookupResult.NavigateToProfile(target.pubkey))
                return
            }
            null -> {}
        }

        // Not a reference that decodes: no note is being looked up, so
        // "Looking up note..." can't show over an ordinary search.
        _pendingNoteId.value = null

        // Standard search path
        if (text.length >= 2) {
            startRendering(text.trim())
            _isSearching.value = true
            // The row of sources is there from the first key, so it can't push the list down later.
            _sources.value = nostrService.plannedSearchSources()
            searchJob = viewModelScope.launch {
                launch { searchInMemory(text) }
                delay(SEARCH_DEBOUNCE_MS)
                performSearch(text)
                saveRecentSearch(text)
            }
        } else {
            _page.value = SearchPage()
            _isSearching.value = false
            refreshDiscovery(force = true)
        }
    }

    /** The field's clear (x): empties the query and puts the result tab back on All (iOS clearSearch). */
    fun clearSearch() {
        _pendingNoteId.value = null
        setQuery("")
        _resultFilter.value = SearchResultFilter.ALL
    }

    fun toggleOutside() {
        _fold.value = Fold(open = !_fold.value.open, tapped = true)
    }

    fun setResultFilter(filter: SearchResultFilter) {
        _resultFilter.value = filter
    }

    /** Narrows what is shown, at once: the results on hand are filtered again, the relays aren't asked. */
    fun setFilter(filter: SearchFilter) {
        if (_filter.value == filter) return
        _filter.value = filter
        render()
    }

    /** The saved people and notes that match, on screen before the pause is over. */
    private suspend fun searchInMemory(query: String) {
        val matcher = SearchTermMatcher.create(query) ?: return
        val saved = nostrService.profiles.value
        val notes = feedService.notes.value
        val hidesOwn = hidesOwnNotes
        instant = withContext(Dispatchers.Default) {
            val circle = circleNow()
            SearchInstantLocal.match(
                query.trim(), matcher, saved.values, notes, circle,
                blocked = feedService.blockedHexForActiveAccount(),
                skipAuthors = if (hidesOwn) circle.own else emptySet(),
                isCancelled = { !isActive },
            )
        }
        render()
    }

    /** Starts a session for [query] (phone + Mac relay + search relays) and streams its state into the screen. */
    private suspend fun performSearch(query: String) {
        val circle = withContext(Dispatchers.Default) { circleNow() }
        val started = nostrService.startSearch(query = query, includeGlobal = true, follows = circle.follows, wot = circle.web)
        if (started == null) {
            streamDone = true
            render()
            return
        }
        session = started
        requestedAuthors.clear()
        sessionJob = viewModelScope.launch {
            started.state.collect { state ->
                streamed = state.results
                streamDone = !state.isRunning
                _sources.value = state.sources
                render()
                requestMissingAuthors(state.results.notes)
            }
        }
    }

    /** Your accounts, follows and web. Built again when they change, or after [CIRCLE_TTL_MS]: the web is a large union. */
    private fun circleNow(): PeopleSearchRank.Circle {
        val follows = feedService.followedPubkeys.value
        val copy = feedService.discoveryReach.copy.value
        val made = listOf(System.identityHashCode(follows), System.identityHashCode(copy), nostrService.activeHexPubkey,
            System.currentTimeMillis() / CIRCLE_TTL_MS)
        circle?.takeIf { it.first == made }?.let { return it.second }
        return PeopleSearchRank.Circle(
            own = nostrService.ownSearchPubkeys(),
            follows = follows.toSet(),
            web = feedService.webOfTrustForRanking(),
            copy = copy,
        ).also { circle = made to it }
    }

    private fun render() { renders.trySend(Unit) }

    /**
     * Builds [query]'s pages off the main thread, one at a time and only the
     * newest state. Each query has its own loop: a page being built for the
     * last one can't hold the next one up.
     */
    private fun startRendering(query: String) {
        renderJob?.cancel()
        val asked = Channel<Unit>(Channel.CONFLATED)
        renders = asked
        renderJob = viewModelScope.launch {
            for (ask in asked) {
                val done = streamDone
                val found = streamed
                val saved = instant
                val from = session
                val hidesOwn = hidesOwnNotes
                val built = withContext(Dispatchers.Default) {
                    SearchPageBuilder.build(
                        SearchPageInputs(
                            query = query, streamed = found, instant = saved, circle = circleNow(), filter = _filter.value,
                            activeHex = nostrService.activeHexPubkey, blocked = feedService.blockedHexForActiveAccount(),
                            mutes = configStore.config.value.muteRulesForActiveAccount(), hidesOwnNotes = hidesOwn,
                            authorOf = { feedService.findNote(it)?.pubkey }, onPhone = { from?.onPhone(it).orEmpty() },
                        ),
                    )
                }
                if (built.opensOutside && !_fold.value.open && outsideAutoOpenedFor != query) {
                    outsideAutoOpenedFor = query
                    _fold.value = Fold(open = true)
                }
                _page.value = built
                if (done) _isSearching.value = false
            }
        }
    }

    /** Note authors from outside the follow graph have no cached profile yet. */
    private fun requestMissingAuthors(notes: List<FeedNote>) {
        val fresh = notes.asSequence().map { it.pubkey }.filter { requestedAuthors.add(it) }.toList()
        if (fresh.isNotEmpty()) nostrService.fetchMissingProfiles(fresh)
    }

    private fun stopSession() {
        sessionJob?.cancel()
        sessionJob = null
        session?.cancel()
        session = null
        renderJob?.cancel()
        streamed = GlobalSearchResults()
        streamDone = false
        instant = GlobalSearchResults()
        _sources.value = emptyList()
    }

    override fun onCleared() {
        stopSession()
        super.onCleared()
    }

    fun profileFor(pubkey: String): FeedProfile? = profiles.value[pubkey]

    // ── Quoted note resolution (embedded nostr:note1/nevent1 previews) ──

    val quotedNotesCache = feedService.quotedNotes

    fun quotedNoteFor(identifier: String): FeedNote? = feedService.quotedNoteFor(identifier)

    fun fetchMissingQuotedNotes(identifiers: List<String>) =
        feedService.fetchMissingQuotedNotes(identifiers)

    fun fetchMissingQuotedProfiles(identifiers: List<String>) =
        feedService.fetchMissingQuotedProfiles(identifiers)

    // ── Recent Searches ─────────────────────────────────────────────

    fun saveRecentSearch(query: String) {
        val trimmed = query.trim()
        if (trimmed.length < 2) return
        val current = _recentSearches.value.toMutableList()
        current.removeAll { it.equals(trimmed, ignoreCase = true) }
        current.add(0, trimmed)
        val capped = current.take(MAX_RECENT)
        _recentSearches.value = capped
        configStore.update { it.copy(recentSearches = capped) }
    }

    fun clearRecentSearches() {
        _recentSearches.value = emptyList()
        configStore.update { it.copy(recentSearches = emptyList()) }
    }

    // ── Discovery (Trending) ────────────────────────────────────────

    private fun refreshDiscovery(force: Boolean = false) {
        if (_query.value.trim().isNotEmpty()) return
        val now = System.currentTimeMillis()
        if (!force && now - lastDiscoveryRefresh < TRENDING_THROTTLE_MS) return
        lastDiscoveryRefresh = now

        viewModelScope.launch(Dispatchers.Default) {
            val hashtags = computeTrendingHashtags()
            withContext(Dispatchers.Main.immediate) { _trendingHashtags.value = hashtags }
        }
    }

    private fun computeTrendingHashtags(): List<String> {
        val counts = mutableMapOf<String, Int>()
        for (note in feedService.notes.value) {
            for (tag in note.tags) {
                if (tag.size >= 2 && tag[0] == "t") {
                    val hashtag = tag[1].lowercase()
                    counts[hashtag] = (counts[hashtag] ?: 0) + 1
                }
            }
        }
        return counts.entries
            .sortedByDescending { it.value }
            .take(MAX_TRENDING)
            .map { it.key }
    }
}
