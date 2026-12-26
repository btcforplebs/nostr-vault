package com.nostrvault.ui.screens.profile

import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.remote.LookupSocketPool
import com.nostrvault.service.relayloading.LoadResult
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * One list of a profile (their own posts, or the ones that tag them): what is
 * on the page, what waits, and where each relay is ([ProfileRelayCursors]).
 * It outlives the streams that fill it: leaving the page, a refresh and a
 * return keep what waits waiting. Relay callbacks come from any thread, so
 * everything here takes its lock.
 */
internal class ProfileTimeline(private val now: () -> Long = { System.currentTimeMillis() / 1000 }) {
    private var lists = ProfileTimelineOrder.Lists()
    private var cursors = ProfileRelayCursors()
    private var catchUp: ProfileCatchUp? = null
    private val seenIds = HashSet<String>()
    private val trusted = HashSet<String>()
    private var openedAt = 0L
    /** Where the last page left the list: everything above is here. */
    private var lastFloor: Long? = null
    /** The book of the page in flight. */
    private var paging: ProfileRelayCursors? = null
    private var asked = HashSet<String>()
    private var witness: String? = null
    /** The open stream's relays. */
    private val open = LinkedHashSet<String>()
    private val urls = HashMap<String, String>()
    /** Relays only the engine pages, asked by the app for new posts alone. */
    private val forNewOnly = HashSet<String>()
    /** Answers still to come for pages that ran out of time, by when they must be here: they aren't the next page's. */
    private val owed = HashMap<String, ArrayDeque<Long>>()
    /** This phone's relays asked for the page and not read to the end. */
    private val unread = HashSet<String>()

    private val _shown = MutableStateFlow<List<FeedNote>>(emptyList())
    val shown: StateFlow<List<FeedNote>> = _shown.asStateFlow()
    private val _hasMore = MutableStateFlow(true)
    val hasMore: StateFlow<Boolean> = _hasMore.asStateFlow()

    /** The page is scrolled to its top: only then do early posts step back for newer ones. */
    @get:Synchronized @set:Synchronized
    var readerAtTop = true
        set(v) {
            val back = v && !field
            field = v
            if (back && (lists.early.isNotEmpty() || catchUp != null)) place()
        }

    private fun key(url: String) = LookupSocketPool.relayKey(url)

    /** The opening page fills the stretch above what was here, or on a first load the list itself. */
    private val openingBook get() = catchUp?.cursors ?: cursors

    // ── Posts ──

    /** False when it is here already. [kept]: from the last visit, whose posts had no gap between them. */
    @Synchronized
    fun add(notes: List<FeedNote>, kept: Boolean = false): Boolean {
        val fresh = notes.filter { seenIds.add(it.id) }
        if (kept) trusted += notes.map { it.id }
        if (fresh.isEmpty()) return false
        val one = fresh.singleOrNull()
        if (one != null && catchUp == null && lists.early.isEmpty() && cursors.isSettled) {
            // Nothing else can move: straight to its place.
            lists = if (cursors.shows(one.createdAt.time / 1000)) lists.copy(shown = ProfileNoteOrder.inserted(lists.shown, one))
            else lists.copy(held = ProfileNoteOrder.inserted(lists.held, one))
            publish()
        } else place(fresh)
        return true
    }

    /** Taken back or deleted. */
    @Synchronized
    fun drop(id: String) {
        if (!seenIds.remove(id)) return
        lists = lists.copy(shown = lists.shown.filter { it.id != id }, held = lists.held.filter { it.id != id })
        publish()
    }

    /** Another person's profile. */
    @Synchronized
    fun reset() {
        lists = ProfileTimelineOrder.Lists(); cursors = ProfileRelayCursors(); catchUp = null
        seenIds.clear(); trusted.clear(); open.clear()
        forNewOnly.clear(); owed.clear(); unread.clear()
        openedAt = 0; lastFloor = null; paging = null
        publish()
        _hasMore.value = true
    }

    @get:Synchronized
    val isEmpty: Boolean get() = lists.shown.isEmpty() && lists.held.isEmpty()

    /** What the next visit may show at once: the posts with no gap between them. Empty while that isn't known. */
    @Synchronized
    fun wholeNotes(): List<FeedNote> =
        if (!cursors.isSettled || catchUp != null) emptyList() else lists.shown.filter { it.id !in lists.early }

    private fun place(adding: List<FeedNote> = emptyList()) {
        val gap = catchUp
        lists = ProfileTimelineOrder.place(lists, adding, cursors, gap, trusted, readerAtTop)
        if (gap?.isFilled == true) catchUp = null
        publish()
    }

    private fun publish() {
        if (_shown.value != lists.shown) _shown.value = lists.shown
        _hasMore.value = cursors.hasMore || waitsBelow()
    }

    /** Posts wait under the end of the list. New ones waiting above it for the rest of theirs aren't what its end is about. */
    private fun waitsBelow(): Boolean {
        val oldest = lists.held.lastOrNull() ?: return false
        val gap = catchUp
        return gap == null || lists.cut || oldest.createdAt.time / 1000 <= gap.joinAt
    }

    // ── The opening page ──

    /**
     * A stream opens. With posts here that are known to be whole, the new ones
     * above them are caught up on and the list keeps its place; with none it
     * is a first load. True for a first load.
     */
    @Synchronized
    fun start(): Boolean {
        val whole = lists.shown.filter { it.id !in lists.early }
        catchUp = catchUp?.again() ?: whole.firstOrNull()?.let {
            ProfileCatchUp(minOf(it.createdAt.time / 1000, openedAt), whole.mapTo(HashSet()) { n -> n.id })
        }
        if (catchUp == null) { cursors = ProfileRelayCursors(); lastFloor = null }
        else if (cursors.hasMore) cursors.rereadLocal(lastFloor ?: now())
        open.clear(); forNewOnly.clear(); owed.clear()
        openedAt = now()
        return catchUp == null
    }

    /** The stream asks [url]. Before the REQ goes out, so its answer can't come first. */
    @Synchronized
    fun opens(url: String, isLocal: Boolean) {
        urls[key(url)] = url
        if (open.add(key(url))) openingBook.opens(key(url), isLocal)
    }

    /** The app's relays this list was read from before: on a return each is asked again. */
    @Synchronized fun known(): List<String> = cursors.appRelays.mapNotNull { urls[it] }

    /** Relays only the engine pages. */
    @Synchronized fun engineOnly(): List<String> = cursors.engineOnly

    /** The app asks [url] for new posts only: the engine pages it for the rest. */
    @Synchronized
    fun opensForNew(url: String) {
        forNewOnly.add(key(url))
        if (catchUp != null) opens(url, isLocal = false)
    }

    @Synchronized fun waitsFor(who: String) = openingBook.waitsFor(who)
    @Synchronized fun isWaitingFor(who: String): Boolean = openingBook.state(who) == ProfileRelayCursors.State.UNKNOWN
    @Synchronized fun forget(who: String) { cursors.forget(who); catchUp?.cursors?.forget(who); place() }

    @Synchronized
    fun openingAnswered(url: String, others: Int = 0) {
        if (key(url) in forNewOnly && openingBook.state(key(url)) == null) return
        open.add(key(url))
        openingBook.openingAnswered(key(url), others)
        place()
    }

    @Synchronized fun openingFailed(url: String, sent: Boolean = true) { openingBook.openingFailed(key(url), sent); place() }

    @get:Synchronized
    val isOpening: Boolean get() = openingBook.isOpening

    /** The opening page is over. True when no relay answered it. [localsRun]: the engine runs in this phone's own relays. */
    @Synchronized
    fun openingOver(localsRun: Boolean = true): Boolean {
        val book = openingBook
        book.endOpening()
        val silent = book.nobodyAnswered(book.settleRound(localsRun))
        rememberFloor()
        place()
        return silent && _hasMore.value && catchUp == null
    }

    /** The stream closed. What waits goes on waiting. */
    @Synchronized
    fun stop() {
        paging = null
        cursors.cancelRounds()
        catchUp?.cursors?.cancelRounds()
        open.clear(); owed.clear()
    }

    /** A refresh: relays set aside get a fresh chance. */
    @Synchronized fun bringBackAside() = cursors.bringBackAside()

    // ── A page of older posts ──

    /** The list ends above a stretch of new posts still to come: those first. */
    @get:Synchronized
    val isCut: Boolean get() = lists.cut

    @get:Synchronized
    val isCatchingUp: Boolean get() = catchUp != null

    /** A page of the stretch above what was here ([stretch]), or of older posts. */
    @Synchronized
    fun beginPage(stretch: Boolean) {
        val book = (if (stretch) catchUp?.cursors else null) ?: cursors
        paging = book
        asked = HashSet()
        unread.clear()
        witness = book.witness(open)
    }

    /** The `until` to ask [url] from; null to leave it out. */
    @Synchronized
    fun ask(url: String): Long? {
        val book = paging ?: return null
        val k = key(url)
        if (k in forNewOnly && book.state(k) == null) return null
        if (book.isLocal(k) || !asked.add(k)) return null
        return book.ask(k, now(), witness = k == witness)
    }

    /** As [ask], for this phone's own relays. [again]: finished ones too, down from the last floor. */
    @Synchronized
    fun askLocal(url: String, again: Boolean): Long? {
        val book = paging ?: return null
        val k = key(url)
        if (!book.isLocal(k)) return null
        return book.ask(k, now(), again = if (again) lastFloor ?: now() else null)?.also { unread.add(k) }
    }

    /** This phone's relays were read to the end of the page: what the engine stored there is here. */
    @get:Synchronized
    val localWasRead: Boolean get() = unread.isEmpty()

    /** A relay the list waits for was silent on the last page ([stretch]: of the new posts above it). */
    @Synchronized fun hasSilent(stretch: Boolean): Boolean = ((if (stretch) catchUp?.cursors else null) ?: cursors).hasSilent

    @get:Synchronized
    val isAsking: Boolean get() = paging?.isAsking == true

    @Synchronized fun isAsking(url: String): Boolean = paging?.inRound(key(url)) == true

    /** Time is up for who is still asked. */
    @Synchronized fun endRounds() { paging?.endRounds()?.forEach { owed.getOrPut(it, ::ArrayDeque).addLast(now() + LATE_S) } }

    /** True when [url]'s word is about an earlier page. */
    private fun isLate(url: String): Boolean {
        val due = owed[key(url)] ?: return false
        while (due.isNotEmpty() && due.first() < now()) due.removeFirst()
        return due.removeFirstOrNull() != null
    }

    /** This phone's own relays were read, for what the engine stored; the opening page goes on. */
    @Synchronized fun endLocal() { endRounds(); paging = null }

    /** The page is over and everything it brought is here. True when no relay answered. */
    @Synchronized
    fun endPage(localsRun: Boolean = true): Boolean {
        val book = paging ?: return false
        endRounds()
        book.missUnasked(asked)
        paging = null
        val silent = book.nobodyAnswered(book.settleRound(localsRun))
        rememberFloor()
        place()
        return silent && _hasMore.value
    }

    private fun rememberFloor() { if (cursors.isSettled) lastFloor = cursors.floor ?: lastFloor }

    // ── What relays send ──

    /** Before the post itself is added. */
    @Synchronized
    fun seen(url: String, createdAt: Long) {
        val k = key(url)
        val page = paging
        if (page != null && page.inRound(k)) page.seen(k, createdAt) else openingBook.seen(k, createdAt)
    }

    @Synchronized fun answered(url: String) { if (isLate(url)) return; if (isAsking(url)) unread.remove(key(url)); paging?.answered(key(url)); place() }
    /** Not [sent]: the page never went out to [url]. */
    @Synchronized fun missed(url: String, sent: Boolean = true) {
        if (isLate(url)) return
        if (sent) paging?.missed(key(url)) else paging?.unsent(key(url))
        place()
    }

    // ── The engine ──

    @get:Synchronized
    val engineHasMore: Boolean get() = cursors.engineHasMore

    @Synchronized fun engineStartsOver() = cursors.engineStartsOver()

    /** [res] null: it said nothing in time, or, not [sent], it isn't running. */
    @Synchronized
    fun applyEngine(res: LoadResult?, asked: Long, sent: Boolean = true) {
        if (res == null) cursors.engineMissed(sent) else cursors.applyEngine(res.cursors, res.floor, res.done, asked)
    }

    private companion object {
        /** Every page is over by then: a relay has 10 s for one (NostrService.OLDER_PAGE_TIMEOUT_MS). */
        const val LATE_S = 12L
    }
}
