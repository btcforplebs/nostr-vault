package com.nostrvault.ui.screens.profile

import com.nostrvault.service.relayloading.EngineProfileTurns
import com.nostrvault.service.relayloading.LoadResult
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Asks for a profile's pages, one at a time, and moves the lists only as far
 * as every relay has got. A page of older posts has two stages: the network
 * (the engine for its relays, the open stream for the rest, each relay from
 * its own cursor), then this phone's own relays, since /feed doesn't send
 * again what it held already. Twin of iOS `ProfileFeedLoader+Paging`.
 */
internal class ProfilePager(
    private val scope: CoroutineScope,
    val notes: ProfileTimeline,
    val tagged: ProfileTimeline,
    private val engine: Engine,
    /** How many posts a tab shows now. */
    private val visible: (ProfileSection) -> Int,
    private val section: () -> ProfileSection,
    /** The list may be whole now: worth keeping for the next visit. */
    private val onSettled: () -> Unit,
    private val now: () -> Long = { System.currentTimeMillis() / 1000 },
) {
    interface Engine {
        val isRunning: Boolean
        /** A page of [pubkey]'s posts; null when it couldn't answer. */
        suspend fun load(pubkey: String, until: Long): LoadResult?
        /** Puts the posts that came back in the answer on the list. */
        fun show(res: LoadResult)
    }

    /** The open stream: asks its relays for a page, each from the `until` it is given; null leaves one out. */
    fun interface Stream { fun ask(tagged: Boolean, untilFor: (String) -> Long?) }

    private class Session(val pubkey: String, val stream: Stream) {
        val opened = CompletableDeferred<Unit>()
        val jobs = mutableListOf<Job>()
        val catchingUp = mutableSetOf<Boolean>()
    }

    /** Not [sent]: the engine wasn't running, or stopped before it answered. */
    private class EngineAnswer(val res: LoadResult?, val asked: Long, val sent: Boolean = true)

    /** What the ends of the lists show, by list (true: Tagged). */
    data class Ends(
        val loading: Set<Boolean> = emptySet(),
        val noAnswer: Set<Boolean> = emptySet(),
        /** Pages in a row that brought a tab nothing. */
        val quiet: Map<ProfileSection, Int> = emptyMap(),
        /** Moves with every page, so an end still on screen asks again. */
        val turn: Int = 0,
    )

    val ends = MutableStateFlow(Ends())
    private var live: Session? = null
    /** One page at a time: a relay's posts don't say which page they are for. */
    private val oneAtATime = Mutex()
    /** Moves whenever a relay says something. */
    private val heard = MutableStateFlow(0)
    /** The top of this page's scroll in the engine; null when it has none, or an answer was lost. */
    private var engineTop: Long? = null
    /** Engine answers whose posts haven't been read out of /feed yet: they don't move the list. */
    private val unapplied = ArrayList<EngineAnswer>()
    /** When each list's last page ended. */
    private val endedAt = HashMap<Boolean, Long>()

    private fun list(isTagged: Boolean) = if (isTagged) tagged else notes

    fun relaySpoke() = heard.update { it + 1 }

    private suspend fun waitUntil(ms: Long, done: () -> Boolean) { withTimeoutOrNull(ms) { heard.first { done() } } }

    private fun Session.launch(block: suspend CoroutineScope.() -> Unit) { jobs += scope.launch(block = block) }

    // ── The opening page ──

    /**
     * The stream is about to start: its relays are in the lists already
     * ([ProfileTimeline.opens]). [asksEngine]: a first load through the engine;
     * [onEngine] hears its answer, null when it couldn't.
     */
    fun open(pubkey: String, stream: Stream, asksEngine: Boolean, onEngine: suspend (LoadResult?) -> Unit) {
        val s = Session(pubkey, stream)
        live = s
        if (asksEngine) unapplied.clear()
        if (asksEngine) engineTop = null // a first load is a scroll of its own
        ends.update { Ends(turn = it.turn + 1) }
        s.launch {
            val answer = if (asksEngine) askEngine(s) else null
            if (answer != null) onEngine(answer.res)
            waitUntil(ProfileFirstLoad.LIST_WAIT_MS + ProfileFirstLoad.EOSE_WAIT_MS) { !notes.isWaitingFor(ProfileRelayCursors.OUTBOX) }
            waitUntil(ProfileFirstLoad.EOSE_WAIT_MS) { !notes.isOpening && !tagged.isOpening }
            if (answer?.res != null) {
                notes.beginPage(stretch = false)
                unapplied += answer
                readLocal(s, isTagged = false, again = true)
                applyEngine()
                notes.endLocal()
            }
            val silent = setOf(false, true).filterTo(HashSet()) { list(it).openingOver(engine.isRunning) }
            for (t in listOf(false, true)) endedAt[t] = now()
            ends.update { it.copy(noAnswer = silent, turn = it.turn + 1) }
            onSettled()
            s.opened.complete(Unit)
            catchUp(s, isTagged = false)
            if (section() == ProfileSection.TAGGED) catchUp(s, isTagged = true)
        }
    }

    /** Off screen, or a new stream follows: pages in flight end, what waits goes on waiting. */
    fun close() {
        live?.jobs?.forEach { it.cancel() }
        live = null
        notes.stop(); tagged.stop()
        ends.update { Ends(turn = it.turn + 1) }
    }

    /** Another person's profile. */
    fun reset() { notes.reset(); tagged.reset(); engineTop = null; unapplied.clear(); endedAt.clear() }

    // ── Pages ──

    /** The end of [tab]'s list came on screen. */
    fun loadOlder(tab: ProfileSection) = loadOlder(tab, byHand = false)

    private fun loadOlder(tab: ProfileSection, byHand: Boolean) {
        val s = live ?: return
        val isTagged = tab == ProfileSection.TAGGED
        if (!tab.isNoteList || isTagged in ends.value.loading || !list(isTagged).hasMore.value) return
        ends.update { it.copy(loading = it.loading + isTagged) }
        s.launch {
            s.opened.await()
            val silent = page(s, isTagged, tab, stretch = list(isTagged).isCut, byHand)
            ends.update { it.copy(loading = it.loading - isTagged, turn = it.turn + 1) }
            if (!silent) catchUp(s, isTagged)
        }
    }

    /** What the end of [tab]'s list shows now. */
    fun endOf(tab: ProfileSection): ProfileListEnd {
        val isTagged = tab == ProfileSection.TAGGED
        val e = ends.value
        return ProfileListEnd.of(
            hasMore = tab.isNoteList && list(isTagged).hasMore.value,
            loading = isTagged in e.loading, noAnswer = isTagged in e.noAnswer, paused = (e.quiet[tab] ?: 0) >= QUIET_PAGES,
        )
    }

    /** Try again, or on by hand after pages with nothing for this tab. */
    fun retry(tab: ProfileSection) {
        ends.update { it.copy(noAnswer = it.noAnswer - (tab == ProfileSection.TAGGED), quiet = it.quiet - tab) }
        loadOlder(tab, byHand = true)
    }

    /** Tagged is caught up on when it is looked at. */
    fun tabChosen(tab: ProfileSection) {
        val s = live ?: return
        if (tab == ProfileSection.TAGGED && s.opened.isCompleted) s.launch { catchUp(s, isTagged = true) }
    }

    /** Fills the stretch above what was here by itself, up to a point; past that the end of the list asks. */
    private suspend fun catchUp(s: Session, isTagged: Boolean) {
        if (!s.catchingUp.add(isTagged)) return
        var bar = false // this put the loading bar up, not a page somebody asked for
        try {
            var pages = 0
            while (list(isTagged).isCatchingUp && pages++ < CATCH_UP_PAGES) {
                if (list(isTagged).isCut && isTagged !in ends.value.loading) { bar = true; ends.update { it.copy(loading = it.loading + isTagged) } }
                if (page(s, isTagged, if (isTagged) ProfileSection.TAGGED else section(), stretch = true)) break
            }
        } finally {
            s.catchingUp.remove(isTagged)
            if (live === s) ends.update { it.copy(loading = if (bar) it.loading - isTagged else it.loading, turn = it.turn + 1) }
        }
    }

    /** True when no relay answered. */
    private suspend fun page(s: Session, isTagged: Boolean, tab: ProfileSection, stretch: Boolean, byHand: Boolean = false): Boolean {
        // The end of the list asks again at once: two pages in a second would write off a relay that dropped for a moment.
        if (!byHand && list(isTagged).hasSilent(stretch)) delay((RETRY_S - (now() - (endedAt[isTagged] ?: 0))).coerceIn(0, RETRY_S) * 1000)
        return oneAtATime.withLock { pageNow(s, isTagged, tab, stretch) }.also { endedAt[isTagged] = now() }
    }

    private suspend fun pageNow(s: Session, isTagged: Boolean, tab: ProfileSection, stretch: Boolean): Boolean {
        val list = list(isTagged)
        val before = visible(tab)
        // Its end is the stretch's, or it isn't about this page at all.
        val atEnd = !stretch || list.isCut
        list.beginPage(stretch)
        var answer: EngineAnswer? = null
        coroutineScope {
            val asked = if (!isTagged && !stretch && notes.engineHasMore) async { askEngine(s) } else null
            s.stream.ask(isTagged) { list.ask(it) }
            waitUntil(NETWORK_WAIT_MS) { !list.isAsking }
            list.endRounds()
            answer = asked?.await()
        }
        answer?.let { if (it.res == null) notes.applyEngine(null, it.asked, it.sent) else unapplied += it }
        val reads = !isTagged && !stretch && unapplied.isNotEmpty()
        readLocal(s, isTagged, again = reads)
        if (reads) applyEngine()
        val silent = list.endPage(engine.isRunning)
        ends.update {
            if (!atEnd) it.copy(turn = it.turn + 1)
            else it.copy(
                noAnswer = if (silent) it.noAnswer + isTagged else it.noAnswer - isTagged,
                quiet = if (visible(tab) > before) it.quiet - tab else it.quiet + (tab to (it.quiet[tab] ?: 0) + 1),
                turn = it.turn + 1,
            )
        }
        return silent
    }

    /** Only once /feed was read to the end: until then a gap could open where its posts belong. Else kept for the next read. */
    private fun applyEngine() {
        if (!notes.localWasRead) return
        unapplied.forEach { notes.applyEngine(it.res, it.asked) }
        unapplied.clear()
    }

    private suspend fun readLocal(s: Session, isTagged: Boolean, again: Boolean) {
        val list = list(isTagged)
        s.stream.ask(isTagged) { list.askLocal(it, again) }
        waitUntil(LOCAL_WAIT_MS) { !list.isAsking }
        list.endRounds()
    }

    private suspend fun askEngine(s: Session): EngineAnswer {
        if (!engine.isRunning) return EngineAnswer(null, 0, sent = false)
        val asked = EngineProfileTurns.until(s.pubkey, this, engineTop, now())
        if (asked != engineTop) notes.engineStartsOver()
        // Each call moves the engine's cursors: an answer that never gets here would leave a gap, so the next starts over.
        engineTop = null
        val res = engine.load(s.pubkey, asked) ?: return EngineAnswer(null, asked, sent = engine.isRunning)
        engine.show(res)
        // It can't say how far it got: the app pages their relays itself, as without it.
        if (!res.saysHowFar) return EngineAnswer(null, asked)
        engineTop = asked
        return EngineAnswer(res, asked)
    }

    companion object {
        /** A relay is given 10 s for a page (NostrService.OLDER_PAGE_TIMEOUT_MS), then reported as missed. */
        const val NETWORK_WAIT_MS = 10_500L
        const val LOCAL_WAIT_MS = 4_000L
        const val CATCH_UP_PAGES = 8
        /** A page of its own accord waits this long after one a relay was silent on. */
        const val RETRY_S = 5L
        /** Pages in a row that bring a tab nothing before it stops asking by itself. */
        const val QUIET_PAGES = 8
    }
}
