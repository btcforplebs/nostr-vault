package com.nostrvault.service.groups

import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.groups.RelayServiceRules
import com.nostrvault.data.remote.RelayConnection
import com.nostrvault.data.remote.WebSocketClient.ConnectionState
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull

/**
 * The posts of the Groups feed: what the one chosen relay keeps, newest first,
 * and nothing else. Saved posts show at once, then the relay's own come in on
 * a single connection, on which everything the feed wants is asked (posts,
 * who is live, older pages, quoted posts). It signs in only where the group
 * chats do. Everything here runs on [queue], one thing at a time and never on
 * the main thread, and a burst is drawn a few times a second at most. Posts
 * newer than the one you are reading wait until you are at the top.
 * Apple twin: GroupsFeedModel.swift and GroupsFeedLine.swift.
 */
internal class GroupsFeedReader(
    private val scope: CoroutineScope,
    private val queue: CoroutineDispatcher,
    private val files: GroupsFeedFiles,
    private val connect: (String) -> RelayConnection,
    private val verify: (JsonObject) -> Boolean,
    private val neverConnect: (String) -> Boolean,
    private val gate: () -> GroupsFeedBook.Gate,
    private val events: Events,
) {
    /** What the feed passes on, on [queue]. */
    interface Events {
        /** New posts and their JSON, for reposting them. */
        fun arrived(posts: List<Pair<FeedNote, JsonObject>>)
        /** What the relay (not a special feed of it) turned out to have. */
        fun found(relay: String, notes: Boolean, media: Boolean, complete: Boolean)
        /** A signed announcement of a live video, then [listed] once the relay sent the ones it had. */
        fun stream(relay: String, event: JsonObject)
        fun streamsListed(relay: String)
    }

    enum class Phase { LOADING, READY, NEVER_CONNECT, NO_ANSWER, MEMBERS_ONLY, CHATS_ONLY, REFUSED }

    data class State(
        /** The address these posts came from. */
        val address: String = "",
        val phase: Phase = Phase.LOADING,
        val notes: List<FeedNote> = emptyList(),
        val media: List<FeedNote> = emptyList(),
        /** The relay has posts, but only from people outside your web. */
        val onlyHidden: Boolean = false,
        val loadingOlder: Boolean = false,
        /** New posts above the one you are reading. */
        val waiting: Int = 0,
        /** Quoted posts found on this relay, by id. */
        val quoted: Map<String, FeedNote> = emptyMap(),
    ) {
        val isEmpty: Boolean get() = notes.isEmpty() && media.isEmpty()
    }

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()

    private var relay = ""
    private var address = ""
    private var account = ""
    private var book: GroupsFeedBook? = null
    /** Relays opened since launch, the latest last, so going back to one is instant. */
    private val kept = LinkedHashMap<String, GroupsFeedBook>()
    private var latest = GroupsFeedBook.Shown()

    @Volatile private var line: RelayConnection? = null
    private val lineJobs = mutableListOf<Job>()
    /** Asked again on every connect, by subscription id. */
    private val standing = LinkedHashMap<String, String>()
    /** Asked once and not answered yet; asked again after a drop. */
    private val asked = LinkedHashMap<String, String>()
    private var askedSignedIn = false
    private var leaving: Job? = null
    private var publishing: Job? = null
    private var fresh = ArrayList<Pair<FeedNote, JsonObject>>()

    private var headDone = false
    private var turn = 0
    private var olderSub: String? = null
    private var autoPages = 0
    /** How many showed when the older page was asked for. */
    private var countBefore = 0
    private var wantsMedia = false
    private var atTop = true
    private val lookedFor = HashSet<String>()

    private fun run(work: () -> Unit) { scope.launch(queue) { work() } }

    // ── Opening ──────────────────────────────────────────────────────────

    /** Shows [address]: [relay] itself, or one of its special feeds. */
    fun start(relay: String, address: String, account: String) = run { open(relay, address, account) }

    private fun open(relay: String, address: String, account: String) {
        leaving?.cancel()
        leaving = null
        val same = address == this.address && account == this.account
        if (same && line != null) return
        close()
        if (account != this.account) kept.clear()
        this.relay = relay
        this.address = address
        this.account = account
        autoPages = 0
        if (neverConnect(address)) {
            kept.remove(address)
            book = null
            latest = GroupsFeedBook.Shown()
            _state.value = State(address, Phase.NEVER_CONNECT)
            return
        }
        if (!same || book == null) {
            val known = kept.remove(address)
            val next = known ?: GroupsFeedBook(address, gate(), verify)
            kept[address] = next
            if (kept.size > KEPT_RELAYS) kept.remove(kept.keys.first())
            book = next
            atTop = true
            _state.value = State(address)
            if (known != null) known.regate(gate())
            else files.posts(account, address)?.let { saved -> next.load(saved).also { if (it.isNotEmpty()) events.arrived(it) } }
            publish(all = true)
        }
        dial()
    }

    private fun dial() {
        val book = book ?: return
        headDone = false
        standing[HEAD] = req(HEAD, GroupsFeedAsk.NEWEST)
        standing[PICTURES] = req(PICTURES, GroupsFeedAsk.NEWEST_PICTURES)
        if (address == relay) standing[LIVE] = req(LIVE, *RelayServiceRules.LIVE_FILTERS.toTypedArray())
        val c = connect(address)
        line = c
        // Listening before it dials: nothing it says is missed.
        lineJobs += scope.launch(queue, CoroutineStart.UNDISPATCHED) { c.messages.collect { if (line === c) take(it, book) } }
        lineJobs += scope.launch(queue, CoroutineStart.UNDISPATCHED) {
            c.connectionState.collect { state -> if (line === c && state == ConnectionState.CONNECTED) connected(c, book) }
        }
        // Never spin forever on a relay that doesn't answer. The line keeps trying.
        lineJobs += scope.launch(queue) { delay(ANSWER_MS); if (!headDone && _state.value.phase == Phase.LOADING) gaveUp(Phase.NO_ANSWER) }
        c.connect()
    }

    private fun connected(c: RelayConnection, book: GroupsFeedBook) {
        askedSignedIn = false
        // The page that was coming in is gone: it is asked for again below.
        olderSub?.let { asked.remove(it); olderSub = null; _state.update { s -> s.copy(loadingOlder = false) } }
        headDone = false
        book.beginNewest()
        (standing.values + asked.values).forEach { c.send(it) }
    }

    /** Off screen: the line closes a little later, so a look at a profile doesn't dial again. The posts stay. */
    fun leave() = run {
        if (leaving != null || line == null) return@run
        leaving = scope.launch(queue) { delay(LINGER_MS); leaving = null; close() }
    }

    private fun close() {
        lineJobs.forEach { it.cancel() }
        lineJobs.clear()
        publishing?.cancel()
        publishing = null
        if (fresh.isNotEmpty()) publish()
        val old = line
        line = null
        old?.disconnect()
        standing.clear()
        asked.clear()
        lookedFor.clear()
        olderSub = null
        _state.update { it.copy(loadingOlder = false) }
    }

    /** The feed is gone for good, and [scope] with it. */
    fun closeNow() {
        line?.disconnect()
    }

    /** Pull to refresh, or Try again: a new line; what is on screen stays. */
    fun reload() = run {
        if (address.isEmpty()) return@run
        close()
        if (_state.value.isEmpty) _state.update { it.copy(phase = Phase.LOADING) }
        open(relay, address, account)
    }

    /** Your Never Connect list changed: stop, or start again. */
    fun neverConnectChanged() = run {
        if (address.isEmpty()) return@run
        val now = neverConnect(address)
        if (now == (_state.value.phase == Phase.NEVER_CONNECT)) return@run
        close()
        book = null
        // Off screen it only stops; the feed starts it again when it shows.
        if (now) open(relay, address, account) else _state.value = State(address)
    }

    // ── What comes in ────────────────────────────────────────────────────

    private fun take(text: String, book: GroupsFeedBook) {
        val frame = runCatching { Json.parseToJsonElement(text) as? JsonArray }.getOrNull() ?: return
        val sub = frame.text(1) ?: return
        when (frame.text(0)) {
            "EVENT" -> (frame.getOrNull(2) as? JsonObject)?.let { event(sub, it, book) }
            "EOSE" -> ended(sub, null, book)
            "CLOSED" -> ended(sub, frame.text(2).orEmpty(), book)
            // It may have answered with less before the sign-in, and no word of it: asked again, once (GroupSocket).
            "OK" -> line?.takeIf { it.relayAuthAccepted && !askedSignedIn }?.let { c -> connected(c, book); askedSignedIn = true }
        }
    }

    private fun event(sub: String, event: JsonObject, book: GroupsFeedBook) {
        when {
            sub == LIVE -> if (verify(event)) events.stream(relay, event)
            sub.startsWith(FIND) -> GroupsFeedBook.quoted(event, verify)?.let { note ->
                if (note.id in lookedFor) _state.update { it.copy(quoted = it.quoted + (note.id to note)) }
            }
            sub == HEAD || sub == PICTURES || sub == olderSub -> {
                if (sub == olderSub || (sub == HEAD && !headDone)) book.paged(event)
                val note = book.add(event) ?: return
                fresh += note to event
                publishSoon()
            }
        }
    }

    private fun ended(sub: String, refused: String?, book: GroupsFeedBook) {
        when {
            sub == LIVE -> events.streamsListed(relay)
            sub.startsWith(FIND) -> done(sub)
            sub == HEAD -> {
                if (refused != null) {
                    gaveUp(when { onlyChats(refused) -> Phase.CHATS_ONLY; wantsMember(refused) -> Phase.MEMBERS_ONLY; else -> Phase.REFUSED })
                    // Nothing for the feed, then or later: its button goes when there is another.
                    if (onlyChats(refused) && address == relay) events.found(relay, notes = false, media = false, complete = true)
                    return
                }
                if (headDone) return
                headDone = true
                book.endNewest()
                _state.update { it.copy(phase = Phase.READY) }
                publish()
                book.toSave()?.let { files.save(it, account, address) }
                olderIfSparse()
            }
            sub == PICTURES -> publish()
            sub == olderSub -> {
                done(sub)
                olderSub = null
                if (refused == null) book.endOlder()
                _state.update { it.copy(loadingOlder = false) }
                publish()
                if (refused == null) olderIfSparse(count - countBefore)
            }
        }
    }

    private fun done(sub: String) {
        asked.remove(sub) ?: return
        line?.send("""["CLOSE","$sub"]""")
    }

    /** What is on screen stays, and so does the line: it keeps trying. */
    private fun gaveUp(why: Phase) {
        if (_state.value.isEmpty) _state.update { it.copy(phase = why) }
    }

    // ── On screen ────────────────────────────────────────────────────────

    /** A burst is drawn a few times a second, not once per post. */
    private fun publishSoon() {
        if (publishing != null) return
        publishing = scope.launch(queue) { delay(DRAW_MS); publishing = null; publish() }
    }

    private fun publish(all: Boolean = false) {
        val book = book ?: return
        if (fresh.isNotEmpty()) { events.arrived(fresh); fresh = ArrayList() }
        latest = book.shown()
        val next = latest
        _state.update { now ->
            val waiting = if (all || atTop || wantsMedia) 0 else waiting(next.notes, now.notes.firstOrNull()?.id)
            now.copy(
                notes = next.notes.drop(waiting), media = next.media, waiting = waiting, onlyHidden = next.onlyHidden,
                phase = if (next.notes.isEmpty() && next.media.isEmpty()) now.phase else Phase.READY,
            )
        }
        if (address == relay) events.found(relay, next.hasNotes, next.hasMedia, complete = headDone && book.reachedEnd)
    }

    /** The list's place: at the top, the waiting posts go in. */
    fun isAtTop(now: Boolean) = run {
        atTop = now
        if (now && _state.value.waiting > 0) showAll()
    }

    fun showWaiting() = run { showAll() }

    private fun showAll() = _state.update { it.copy(notes = latest.notes, waiting = 0) }

    /** Which list is on screen. */
    fun showsMedia(now: Boolean) = run {
        wantsMedia = now
        autoPages = 0
        olderIfSparse()
    }

    /** Your web, the shield, your blocks or muted words changed: what is on hand is judged again. */
    fun regate() = run {
        book?.regate(gate())
        publish()
    }

    /** A post of yours sent to this relay, once it took it. */
    fun posted(note: FeedNote) = run {
        if (address != relay) return@run
        book?.insert(note, null)
        publish()
    }

    // ── Older and quoted posts ───────────────────────────────────────────

    /** The end of the list is near. */
    fun older() = run { autoPages = 0; askOlder() }

    private val count: Int get() = if (wantsMedia) latest.media.size else latest.notes.size

    /**
     * Too little to scroll (Media on a chatty relay, or your web hides most),
     * or a page with nothing to show: look further back unasked, a few pages at most.
     */
    private fun olderIfSparse(brought: Int = Int.MAX_VALUE) {
        if (!headDone || autoPages >= AUTO_PAGES || (brought > 0 && count >= if (wantsMedia) 12 else 10)) return
        autoPages++
        askOlder()
    }

    private fun askOlder() {
        val book = book ?: return
        val from = book.floor ?: return
        if (!headDone || olderSub != null || book.reachedEnd || book.isFull || line == null) return
        val sub = "$OLDER${++turn}"
        olderSub = sub
        countBefore = count
        book.beginOlder()
        _state.update { it.copy(loadingOlder = true) }
        ask(sub, GroupsFeedAsk.older(from))
        lineJobs += scope.launch(queue) {
            delay(PAGE_MS)
            if (olderSub != sub) return@launch
            // Half a page may be in: nothing is marked as read, so it is asked for again.
            done(sub)
            olderSub = null
            _state.update { it.copy(loadingOlder = false) }
        }
    }

    /** Quoted posts, looked for on this relay only. */
    fun lookUp(ids: List<String>) = run {
        val new = ids.filter { id -> id.length == 64 && id.all { it in '0'..'9' || it in 'a'..'f' } && id !in lookedFor }.take(60)
        if (new.isEmpty() || line == null) return@run
        lookedFor += new
        ask("$FIND${++turn}", GroupsFeedAsk.ids(new))
    }

    private fun ask(sub: String, filter: JsonObject) {
        val text = req(sub, filter)
        asked[sub] = text
        line?.takeIf { it.connectionState.value == ConnectionState.CONNECTED }?.send(text)
    }

    companion object {
        /** relay29: "blocked: invalid query, must have 'h', 'e' or 'a' tag". It keeps group chats and nothing else. */
        internal fun onlyChats(refused: String): Boolean = refused.contains("must have 'h'", ignoreCase = true)

        private const val HEAD = "gf-new"
        private const val PICTURES = "gf-pics"
        private const val LIVE = "gf-live"
        private const val OLDER = "gf-old-"
        private const val FIND = "gf-find-"
        private const val KEPT_RELAYS = 6
        private const val AUTO_PAGES = 5
        const val LINGER_MS = 15_000L
        const val ANSWER_MS = 10_000L
        const val DRAW_MS = 150L
        private const val PAGE_MS = 8_000L

        private fun req(sub: String, vararg filters: JsonObject) = JsonArray(listOf(JsonPrimitive("REQ"), JsonPrimitive(sub)) + filters).toString()

        private fun JsonArray.text(at: Int): String? = (getOrNull(at) as? JsonPrimitive)?.contentOrNull

        private fun wantsMember(why: String): Boolean = why.lowercase().let { it.startsWith("auth-required") || it.startsWith("restricted") }

        /** How many of [next] are above the post you are reading. */
        fun waiting(next: List<FeedNote>, showing: String?): Int =
            if (showing == null) 0 else next.indexOfFirst { it.id == showing }.coerceAtLeast(0)
    }
}
