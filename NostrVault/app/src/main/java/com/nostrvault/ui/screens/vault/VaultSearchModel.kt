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
 * only your own stuff. Your posts, replies, articles and media come from a
 * walk of the phone relay for your key ([GlobalSearchSession]); the notes you
 * liked, reposted or bookmarked from [engaged], read once and matched in
 * memory. Everyone else's notes are the WoT page's search. Lives on [scope]'s
 * main thread; the walk runs on its own IO sockets and the sorting into
 * sections on [Dispatchers.Default].
 */
internal class VaultSearchModel(
    private val scope: CoroutineScope,
    private val nostrService: NostrService,
    private val feedService: FeedService,
    private val engaged: VaultOwnEngaged = VaultOwnEngaged(nostrService, feedService, null),
) {
    data class Results(
        val notes: List<FeedNote> = emptyList(),
        val hashtags: List<String> = emptyList(),
        val links: List<VaultSearchLogic.Link> = emptyList(),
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

    /** The account in use: whose notes are searched. Empty before sign-in. */
    private fun noteAuthors(): Set<String> =
        setOfNotNull(nostrService.configStore.activeAccountHexPubkey.value.takeIf { it.isNotEmpty() })

    /** Your liked, reposted and bookmarked notes that match [matcher] (off the main thread). */
    private suspend fun engagedMatches(matcher: SearchTermMatcher): List<FeedNote> {
        val notes = engaged.notes()
        return withContext(Dispatchers.Default) {
            val kinds = VaultSearchLogic.NOTE_KINDS.toHashSet()
            notes.filter { it.kind in kinds && matcher.matchesNote(it.content, it.tags) }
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
            val notes = if (searchState.isRunning) searchState.results.notes
            else searchState.results.notes + engagedFound.await()
            land(query, notes, result, authors)
            !searchState.isRunning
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
        land(query, notes + engagedMatches(matcher), Status.IN_MEMORY, authors)
    }

    /** Sorts what was found into sections, off the main thread, and shows it if the field still holds [query]. */
    private suspend fun land(query: String, found: List<FeedNote>, result: Status, authors: Set<String>) {
        val blocked = feedService.blockedHexForActiveAccount()
        val sections = withContext(Dispatchers.Default) {
            sectionsFor(query, found, blocked, authorOf = { feedService.findNote(it)?.pubkey }, authors = authors)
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
         * are never dropped as blocked.
         */
        fun sectionsFor(
            query: String,
            found: List<FeedNote>,
            blocked: Set<String>,
            authorOf: (String) -> String? = { null },
            authors: Set<String> = emptySet(),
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
            )
        }
    }
}
