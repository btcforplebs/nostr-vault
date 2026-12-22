package com.nostrvault.ui.screens.feed.byperson

import android.util.Log
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.data.local.ByPersonSeenPrefs
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.FeedLayoutMode
import com.nostrvault.data.model.FeedMode
import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.muteRulesForActiveAccount
import com.nostrvault.service.FeedFilterEngine
import com.nostrvault.service.FeedService
import com.nostrvault.service.NostrService
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import javax.inject.Inject

/**
 * By person: the people you follow who posted since you last opened them
 * here, newest activity first (rules in [ByPersonRules]). One REQ to the
 * phone's local feed cache, the relay the Following feed already reads and
 * the embedded relay keeps in sync with your follows' relays: no new relays,
 * no network fetch of its own. Read again on open and on pull to refresh.
 * Notes the Following feed already received this session are merged in, so
 * a fresh install shows people before the cache's first sync round has run.
 * iOS `ByPersonModel`.
 */
@HiltViewModel
class ByPersonViewModel @Inject constructor(
    private val nostrService: NostrService,
    private val configStore: ConfigStore,
    private val feedService: FeedService,
    private val seenPrefs: ByPersonSeenPrefs,
) : ViewModel() {

    companion object {
        private const val TAG = "ByPerson"
        private const val TIMEOUT_MS = 6_000L
    }

    /** From the local feed cache's last read. */
    private val _notes = MutableStateFlow<List<FeedNote>>(emptyList())
    /** What the Following feed's own subscription delivered, by id (no extra fetch). */
    private val _fromFeed = MutableStateFlow<Map<String, FeedNote>>(emptyMap())
    private val allNotes get() = (_notes.value + _fromFeed.value.values).distinctBy { it.id }
    private val _seen = MutableStateFlow<Map<String, Long>>(emptyMap())
    /** The cache read's events as JSON, by id: a repost of one carries it, as Following's do. */
    private var rawById: Map<String, String> = emptyMap()

    private val _rows = MutableStateFlow<List<ByPersonRules.Row>>(emptyList())
    val rows: StateFlow<List<ByPersonRules.Row>> = _rows.asStateFlow()

    private val _isLoading = MutableStateFlow(false)
    val isLoading: StateFlow<Boolean> = _isLoading.asStateFlow()

    /** The person whose notes are showing, or null for the list. */
    private val _person = MutableStateFlow<String?>(null)
    val person: StateFlow<String?> = _person.asStateFlow()

    /** The open person's notes, their replies too; [personNotes] leaves those out unless [threaded]. */
    private val _personNotes = MutableStateFlow<List<FeedNote>>(emptyList())

    /**
     * Following's layout: with Threaded View on there, a person's notes show
     * threaded here too, replies under the start of each conversation (Logen
     * 2026-12-10, fa5006a0). By person has no layout button of its own.
     */
    val threaded: StateFlow<Boolean> = configStore.config
        .map(::followingThreaded)
        .stateIn(viewModelScope, SharingStarted.Eagerly, followingThreaded(configStore.config.value))

    /** Newest first: top-level notes, plus their replies when [threaded], and their reposts while the Reposts toggle is on (#3977). */
    val personNotes: StateFlow<List<FeedNote>> = combine(_personNotes, threaded, feedService.showReposts) { all, on, reposts ->
        all.filter { if (on) ByPersonRules.kept(it, reposts) else ByPersonRules.counts(it, reposts) }
    }.stateIn(viewModelScope, SharingStarted.Eagerly, emptyList())

    /** Thread roots the cards fetched land here; the person view regroups when it changes. */
    val parentNotesCache = feedService.parentNotesCache

    val profiles = nostrService.profiles

    private val active = MutableStateFlow(false)
    private var shownFor: String? = null
    private var loadJob: Job? = null

    init {
        viewModelScope.launch {
            combine(_notes, _fromFeed, _seen, feedService.followedPubkeys, feedService.showReposts) { notes, fromFeed, seen, follows, reposts ->
                ByPersonRules.rows((notes + fromFeed.values).distinctBy { it.id }, follows.toSet(), seen, reposts)
            }.collect { _rows.value = it }
        }
        viewModelScope.launch {
            feedService.notes.collect { notes ->
                val follows = feedService.followedPubkeys.value.toHashSet()
                val since = (System.currentTimeMillis() / 1000 - ByPersonRules.WINDOW_SEC) * 1000
                // The raw feed list: a muted word or a blocked author is dropped here, as on the cache read.
                // Off Main: the mute check reads every note's text on each feed emission (Tron, #3369 L2).
                val add = withContext(Dispatchers.Default) { notes.filter { ByPersonRules.owner(it) in follows && it.createdAt.time >= since && shows(it) } }
                if (add.isEmpty()) return@collect
                _fromFeed.value = ByPersonRules.keepNewest(_fromFeed.value + add.associateBy { it.id })
            }
        }
        viewModelScope.launch {
            // The Reposts toggle flipped: read again, with or without reposts (#3977).
            combine(active, configStore.activeAccountHexPubkey, feedService.followedPubkeys, feedService.showReposts) { on, hex, follows, reposts ->
                Triple(on, hex, follows.size to reposts)
            }.distinctUntilChanged().collect { (on, hex, _) ->
                // Off screen keeps the open person: Back from one of their notes comes back to them, not the list.
                // Another account starts on the list.
                if (hex != shownFor) { _person.value = null; shownFor = hex }
                if (on) reload()
            }
        }
    }

    fun setActive(on: Boolean) { active.value = on }

    /** Pull to refresh, and every time the feed opens. */
    fun reload() {
        val account = configStore.activeAccountHexPubkey.value
        val follows = feedService.followedPubkeys.value
        _seen.value = seenPrefs.seen(account)
        // A mute or block added since these came in from the Following feed applies to them now.
        _fromFeed.value = _fromFeed.value.filterValues(::shows)
        val config = configStore.config.value
        val relay = config.localRelayURL("feed") ?: config.nostrURL
        if (follows.isEmpty() || relay == null) {
            _notes.value = emptyList()
            _isLoading.value = false
            return
        }
        loadJob?.cancel()
        _isLoading.value = true
        loadJob = viewModelScope.launch {
            val since = System.currentTimeMillis() / 1000 - ByPersonRules.WINDOW_SEC
            val filter = buildString {
                // Reposts (6, and 16 for anything else) only while the Reposts toggle is on (#3977): off, they
                // would take the read's LIMIT from the notes By person showed before.
                append(if (feedService.showReposts.value) "{\"kinds\":[1,6,16],\"authors\":[" else "{\"kinds\":[1],\"authors\":[")
                append(follows.joinToString(",") { "\"$it\"" })
                append("],\"since\":$since,\"limit\":${ByPersonRules.LIMIT}}")
            }
            val raw = runCatching { nostrService.queryRawEvents(listOf(filter), listOf(relay), TIMEOUT_MS) }
                .onFailure { Log.w(TAG, "read failed: ${it.message}") }
                .getOrDefault(emptyList())
            val parsed = raw.mapNotNull { event -> parseNote(event)?.let { it to event } }
            val notes = parsed.map { it.first }
            // A different account by now: its own read is on the way.
            if (account != configStore.activeAccountHexPubkey.value) return@launch
            rawById = parsed.associate { (note, event) -> note.id to event.toString() }
            _notes.value = notes
            _person.value?.let { showPerson(it, allNotes) }
            _isLoading.value = false
            Log.i(TAG, "read ${raw.size} events, ${notes.size} notes, ${_rows.value.size} people")
            nostrService.fetchMissingProfiles(notes.flatMap { listOf(it.pubkey, it.publisher) }.distinct())
        }
    }

    /** Tap a row: their notes, and they count as seen up to the newest. */
    fun open(pubkey: String) {
        val notes = allNotes
        showPerson(pubkey, notes)
        _person.value = pubkey
        val account = configStore.activeAccountHexPubkey.value
        val next = ByPersonRules.seenAfterOpening(pubkey, notes, _seen.value[pubkey], feedService.showReposts.value) ?: return
        seenPrefs.markSeen(account, pubkey, next)
        _seen.value = _seen.value + (pubkey to next)
    }

    /**
     * Their notes, registered in the feed's note index first: the row actions
     * (like, repost, zap, report, block, broadcast) look a note up there by id,
     * and the cache read's notes were never in it.
     */
    private fun showPerson(pubkey: String, notes: List<FeedNote>) {
        val theirs = ByPersonRules.notesOf(pubkey, notes, withReplies = true, reposts = true)
        for (note in theirs) {
            if (feedService.findNote(note.id) == null) feedService.cacheNote(note)
            if (feedService.getCachedRawEvent(note.id) == null) rawById[note.id]?.let { feedService.cacheRawEvent(note.id, it) }
        }
        _personNotes.value = theirs
    }

    /** Back to the list. */
    fun close() { _person.value = null }

    private fun parseNote(event: JsonObject): FeedNote? = try {
        val id = event["id"]?.jsonPrimitive?.contentOrNull
        val pubkey = event["pubkey"]?.jsonPrimitive?.contentOrNull
        val content = event["content"]?.jsonPrimitive?.contentOrNull
        val createdAt = event["created_at"]?.jsonPrimitive?.longOrNull
        val kind = event["kind"]?.jsonPrimitive?.contentOrNull?.toIntOrNull()
        val tags = event["tags"]?.jsonArray?.map { t -> t.jsonArray.map { it.jsonPrimitive.contentOrNull.orEmpty() } }
        if (id == null || pubkey == null || content == null || createdAt == null || kind == null || kind !in setOf(1, 6, 16) || tags == null) {
            null
        } else {
            FeedNote.fromEvent(id, pubkey, content, tags, createdAt, kind).takeIf(::shows)
        }
    } catch (e: Exception) {
        Log.w(TAG, "unusable event: ${e.message}")
        null
    }

    /**
     * Kept for By person (replies too, and reposts while the Reposts toggle
     * is on, so they never crowd the keepNewest cap with it off; rows and
     * counts take top-level notes and those reposts) and not hidden by a block or a muted
     * word, wherever it came from.
     */
    private fun shows(note: FeedNote): Boolean {
        val blocked = feedService.blockedHexForActiveAccount()
        return ByPersonRules.kept(note, reposts = feedService.showReposts.value) &&
            !FeedFilterEngine.involvesBlocked(note, blocked) { ref -> feedService.findNote(ref)?.pubkey } &&
            !FeedFilterEngine.mutedFor(note, configStore.config.value.muteRulesForActiveAccount(), setOf(nostrService.activeHexPubkey))
    }

    private fun followingThreaded(config: com.nostrvault.relay.HavenConfig): Boolean =
        FeedLayoutMode.resolve(config.feedLayoutModes[FeedMode.FOLLOWING.name]) == FeedLayoutMode.THREADED

    // ── Threaded View: the same grouping and cards as Following ────

    /** A note the feed already holds (a conversation's start), for grouping. */
    fun findNote(id: String): FeedNote? = feedService.findNote(id)

    fun blockedPubkeys(): Set<String> = feedService.blockedHexForActiveAccount()

    /** A thread whose start isn't loaded asks for it, as Following's cards do. */
    fun fetchMissingNote(id: String) = feedService.fetchMissingNote(id)

    /** A quote's note, from the shared note index. */
    fun quotedNoteFor(identifier: String): FeedNote? = feedService.quotedNoteFor(identifier)

    /** Rows are not in the feed's note list; thread and compose screens look notes up there. */
    fun cacheNote(note: FeedNote) = feedService.cacheNote(note)

    /** Quoted notes the shared note index doesn't have yet. */
    fun fetchQuoted(identifiers: List<String>) = feedService.fetchMissingQuotedNotes(identifiers)
}
