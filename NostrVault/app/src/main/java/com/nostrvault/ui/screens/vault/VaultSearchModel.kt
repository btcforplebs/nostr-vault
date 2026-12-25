package com.nostrvault.ui.screens.vault

import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.SearchTermMatcher
import com.nostrvault.data.model.VaultSearchLogic
import com.nostrvault.data.model.VaultSearchLogic.Status
import com.nostrvault.relay.RelayForegroundService
import com.nostrvault.service.FeedFilterEngine
import com.nostrvault.service.FeedService
import com.nostrvault.service.GlobalSearchSession
import com.nostrvault.service.NostrService
import com.nostrvault.service.mergeSearchProfiles
import com.nostrvault.service.ownSearchPubkeys
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.async
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * Runs the Vault's search against the local relay (iOS `VaultSearchModel`):
 * only your own stuff, for every account signed in on this device. Your posts,
 * replies, articles and media come from a walk of the phone relay for your
 * keys ([GlobalSearchSession]); the notes you liked, reposted or bookmarked
 * from [engaged], read once and matched in memory. Old ones it is still
 * fetching from relays join the results when they arrive. Everyone else's notes are the WoT page's search. Lives on [scope]'s
 * main thread; the walk runs on its own IO sockets and the sorting into
 * sections on [Dispatchers.Default].
 */
internal class VaultSearchModel(
    private val scope: CoroutineScope,
    private val nostrService: NostrService,
    private val feedService: FeedService,
    private val engaged: VaultOwnEngaged = VaultOwnEngaged(scope, nostrService, feedService, null),
) {
    data class Results(
        val notes: List<FeedNote> = emptyList(),
        val hashtags: List<String> = emptyList(),
        val links: List<VaultSearchLogic.Link> = emptyList(),
        /** By note: which of your accounts it is from (wrote, liked, reposted or bookmarked it). Empty with one account. */
        val accounts: Map<String, List<String>> = emptyMap(),
    ) {
        fun notes(section: VaultSearchLogic.Section): List<FeedNote> =
            notes.filter { VaultSearchLogic.section(it.kind) == section }

        fun count(section: VaultSearchLogic.Section): Int = when (section) {
            VaultSearchLogic.Section.HASHTAGS -> hashtags.size
            VaultSearchLogic.Section.LINKS -> links.size
            else -> notes(section).size
        }

        val isEmpty: Boolean get() = notes.isEmpty() && hashtags.isEmpty() && links.isEmpty()
    }

    private val state = VaultSearchLogic.QueryState()
    private val _results = MutableStateFlow(Results())
    val results: StateFlow<Results> = _results.asStateFlow()
    private val _status = MutableStateFlow(Status.IDLE)
    val status: StateFlow<Status> = _status.asStateFlow()
    /** The query the results are for. */
    private val _resultsQuery = MutableStateFlow("")
    val resultsQuery: StateFlow<String> = _resultsQuery.asStateFlow()

    private var pending: Job? = null
    private var session: GlobalSearchSession? = null

    /** Your own notes the last finished search found, so late arrivals can join them. */
    private var ownFound: Pair<String, List<FeedNote>>? = null
    private var lateJoin: Job? = null

    /** Every account on this device, the one in use first: whose notes are searched. Empty before sign-in. */
    private fun noteAuthors(): Set<String> = VaultOwnEngaged.accounts(nostrService).toCollection(LinkedHashSet())

    /** The liked, reposted and bookmarked notes of [from] that match [matcher] (off the main thread). */
    private suspend fun matching(from: VaultOwnEngaged.Engaged, matcher: SearchTermMatcher): List<FeedNote> =
        withContext(Dispatchers.Default) {
            val kinds = VaultSearchLogic.NOTE_KINDS.toHashSet()
            from.notes.filter { it.kind in kinds && matcher.matchesNote(it.content, it.tags) }
        }

    private suspend fun engagedMatches(matcher: SearchTermMatcher): List<FeedNote> = matching(engaged.load(), matcher)

    /** The last search's own notes, kept for [joinLateArrivals]; asking once more covers what came while it landed. */
    private suspend fun landed(query: String, own: List<FeedNote>, engagedCount: Int, matcher: SearchTermMatcher) {
        ownFound = query to own
        val now = matching(engaged.found.value, matcher)
        if (now.size != engagedCount && query == state.resultsQuery) land(query, own + now, state.status, noteAuthors())
    }

    /** Old liked notes come in from relays after the search is done: the results on screen take them in. */
    private fun joinLateArrivals() {
        if (lateJoin != null) return
        lateJoin = scope.launch {
            engaged.found.collect { now ->
                val (query, own) = ownFound ?: return@collect
                if (query != state.live || query != state.resultsQuery) return@collect
                val matcher = SearchTermMatcher.create(query) ?: return@collect
                land(query, own + matching(now, matcher), state.status, noteAuthors())
            }
        }
    }

    private fun publishState() {
        _status.value = state.status
        _resultsQuery.value = state.resultsQuery
    }

    /**
     * Searches [query] after a short pause, so typing does not start a walk of
     * the whole store per keystroke. [now] skips the pause (the keyboard's Search).
     */
    fun search(query: String, now: Boolean = false) {
        pending?.cancel()
        pending = null
        when (val next = state.typed(query)) {
            VaultSearchLogic.QueryState.Next.Clear -> {
                stopWalk()
                _results.value = Results()
            }
            // Whatever is still walking is for a query the field has left.
            VaultSearchLogic.QueryState.Next.Keep -> stopWalk()
            is VaultSearchLogic.QueryState.Next.Run -> pending = scope.launch {
                if (!now) delay(DEBOUNCE_MS)
                run(next.query)
            }
        }
        publishState()
    }

    fun cancel() {
        pending?.cancel()
        pending = null
        stopWalk()
        lateJoin?.cancel()
        lateJoin = null
        ownFound = null
        _results.value = Results()
        state.reset()
        publishState()
    }

    private fun stopWalk() {
        session?.cancel()
        session = null
    }

    private suspend fun run(query: String) {
        if (!state.started(query)) return
        publishState()
        stopWalk()
        joinLateArrivals()
        val config = nostrService.configStore.config.value
        val relayUp = RelayForegroundService.relayStatus.value == RelayForegroundService.RelayStatus.RUNNING
        val base = config.nostrURL
        if (!relayUp || base == null) {
            // The relay is still starting: search what the app has loaded rather than show nothing.
            runInMemory(query)
            return
        }
        val matcher = SearchTermMatcher.create(query) ?: return
        val authors = noteAuthors()
        // Read alongside the walk; they join the results when it ends.
        val engagedFound = scope.async { engagedMatches(matcher) }
        val walk = GlobalSearchSession(
            query = query,
            matcher = matcher,
            plan = GlobalSearchSession.Plan(phoneRelayUrl = base, macRelayUrl = null, searchRelays = emptyList()),
            own = nostrService.ownSearchPubkeys(),
            follows = feedService.followedPubkeys.value.toSet(),
            cachedProfiles = nostrService.profiles.value.values.toList(),
            noteKinds = VaultSearchLogic.NOTE_KINDS,
            noteAuthors = authors,
        )
        session = walk
        walk.start()
        // Show what has matched so far while the walk goes on, then the end.
        walk.state.first { searchState ->
            if (session !== walk) return@first true
            val result = statusOf(searchState.isRunning, walk.incomplete)
            if (searchState.isRunning && searchState.results.profiles.isEmpty() && searchState.results.notes.isEmpty()) {
                return@first false
            }
            val own = searchState.results.notes
            if (searchState.isRunning) {
                land(query, own, result, authors)
                return@first false
            }
            val engagedNotes = engagedFound.await()
            land(query, own + engagedNotes, result, authors)
            landed(query, own, engagedNotes.size, matcher)
            true
        }
        if (session === walk) {
            nostrService.mergeSearchProfiles(walk.finishedResults?.profiles.orEmpty())
            session = null
        }
    }

    /** The relay-down fallback: the same matching over the profiles, Vault events and feed notes already in memory. */
    private suspend fun runInMemory(query: String) {
        val matcher = SearchTermMatcher.create(query) ?: return
        val events = nostrService.events
        val feedNotes = feedService.notes.value
        val authors = noteAuthors()
        val notes = withContext(Dispatchers.Default) {
            val kinds = VaultSearchLogic.NOTE_KINDS.toHashSet()
            val seen = HashSet<String>()
            val notes = ArrayList<FeedNote>()
            for (event in events) {
                if (event.kind in kinds && event.pubkey in authors && matcher.matchesNote(event.content, event.tags) && seen.add(event.id)) {
                    notes += FeedNote.fromEvent(event.id, event.pubkey, event.content, event.tags, event.createdAt, event.kind)
                }
            }
            for (note in feedNotes) {
                if (note.kind in kinds && note.pubkey in authors && matcher.matchesNote(note.content, note.tags) && seen.add(note.id)) notes += note
            }
            notes
        }
        val engagedFound = engagedMatches(matcher)
        land(query, notes + engagedFound, Status.IN_MEMORY, authors)
        landed(query, notes, engagedFound.size, matcher)
    }

    /** Sorts what was found into sections, off the main thread, and shows it if the field still holds [query]. */
    private suspend fun land(query: String, found: List<FeedNote>, result: Status, authors: Set<String>) {
        val blocked = feedService.blockedHexForActiveAccount()
        val engagedBy = engaged.found.value.accounts
        val sections = withContext(Dispatchers.Default) {
            sectionsFor(query, found, blocked, authorOf = { feedService.findNote(it)?.pubkey }, authors = authors, engagedBy = engagedBy)
        }
        if (result == Status.SEARCHING) {
            // Matches so far, while the walk is still going: the status stays as it is.
            if (query == state.live) _results.value = sections
            return
        }
        if (!state.landed(query, result)) return
        _results.value = sections
        publishState()
    }

    companion object {
        const val DEBOUNCE_MS = 300L

        /**
         * How a walk stands: still going, or done, or cut short when any route
         * did not reach its end (a timeout, a dropped socket, a CLOSED), so the
         * results never read as everything when kinds may be missing.
         */
        fun statusOf(isRunning: Boolean, incomplete: Boolean): Status = when {
            isRunning -> Status.SEARCHING
            incomplete -> Status.CUT_SHORT
            else -> Status.DONE
        }

        /**
         * The sections for [query]: your own notes and the ones you engaged
         * with ([found]), blocked people's notes taken out, each note once,
         * newest first, and the hashtags and links those notes carry. No
         * People: finding people is the WoT page's search. [authors] (you)
         * are never dropped as blocked. With more than one account, each note
         * says which it is from, in the order of [authors]: its writer, and
         * whoever liked, reposted or bookmarked it ([engagedBy]).
         */
        fun sectionsFor(
            query: String,
            found: List<FeedNote>,
            blocked: Set<String>,
            authorOf: (String) -> String? = { null },
            authors: Set<String> = emptySet(),
            engagedBy: Map<String, Set<String>> = emptyMap(),
        ): Results {
            val kinds = VaultSearchLogic.NOTE_KINDS.toHashSet()
            val notes = found
                .filter { it.kind in kinds && (it.pubkey in authors || !FeedFilterEngine.involvesBlocked(it, blocked, authorOf)) }
                .distinctBy { it.id }
                .sortedByDescending { it.createdAt.time }
            return Results(
                notes = notes,
                hashtags = VaultSearchLogic.hashtags(notes.map { it.content to it.tags }, query),
                links = VaultSearchLogic.links(notes.map { it.id to it.content }),
                accounts = if (authors.size < 2) emptyMap() else notes.associate { note ->
                    note.id to authors.filter { it == note.pubkey || it in engagedBy[note.id].orEmpty() }
                },
            )
        }
    }
}
