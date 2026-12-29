package com.nostrvault.ui.screens.profile

import com.nostrvault.data.remote.LookupSocketPool
import com.nostrvault.service.relayloading.EngineCursor

/**
 * Where each relay is in paging back through one list of a profile, so the
 * list never shows a post with a gap above it. Twin of iOS
 * `ProfilePagingCursors`.
 *
 * Every relay holds its own part of someone's posts. Asking them all for
 * "older than the oldest post shown" let one sparse relay set that post, and
 * what the others held in between was never asked for (jb55's Dec 3 → Nov 5
 * gap). So each relay is paged from its own cursor ([ask]), and a post is
 * shown only once every relay that may hold newer ones has paged past it
 * ([floor]).
 *
 * A relay that sends fewer posts than asked for has likely reached its end:
 * it stops holding the list, and is asked once more to be sure. One that says
 * nothing on two pages while others answer is set aside. Not thread-safe:
 * [ProfileTimeline] calls it under its lock.
 */
class ProfileRelayCursors(private val pageLimit: Int = PAGE_LIMIT) {
    enum class State {
        /** Asked, nothing known yet: nothing can be called complete. */
        UNKNOWN,
        /** May hold posts older than [Relay.until] (inclusive). */
        OPEN,
        /** Has nothing older. */
        EXHAUSTED,
        /** Silent twice while others answered; what it sends later still goes in by date. */
        ASIDE,
    }

    /** UNSENT: the page never went out, which says nothing about the relay. */
    private enum class Ended { ANSWERED, MISSED, UNSENT }

    /** How a page went. */
    enum class Outcome { ANSWERED, NO_ANSWER, NOTHING_ASKED }

    private class Round(val from: Long, val witness: Boolean) { val times = mutableListOf<Long>() }

    private class Relay(val byEngine: Boolean = false) {
        var state = State.UNKNOWN
        /** Where it goes on from while [State.OPEN]. */
        var until = Long.MAX_VALUE
        /** Its last page came up short: it holds nothing back, and is asked once more. */
        var short = false
        /** This phone's own relay: reading it says nothing about the network. */
        var isLocal = false
        var misses = 0
        var silent = false
        /** The last page never went out to it. */
        var unasked = false
        /** The opening page's posts until its EOSE; null once that came or it was asked for an older page. */
        var opening: MutableList<Long>? = null
        /** The opening page doesn't wait for it any more; a late answer still counts. */
        var openingOver = false
        var round: Round? = null
        /** How its last page ended, until [settleRound] counts it. */
        var ended: Ended? = null
        /** Its address, for a relay the engine has said it pages. */
        var url: String? = null
        /** Where the engine last said it still has to page from. */
        var reported: Long? = null

        val isWaitedFor get() = state == State.UNKNOWN || state == State.OPEN
        val holds get() = state == State.OPEN && !short
        val isOpening get() = opening != null && !openingOver
    }

    private val relays = LinkedHashMap<String, Relay>()

    fun state(key: String): State? = relays[key]?.state

    // ── The opening page ──

    /** The opening REQ goes to [key]. Again (a reopened page) leaves its place alone unless nothing is known of it. */
    fun opens(key: String, isLocal: Boolean) {
        val r = relays.getOrPut(key) { Relay() }
        r.isLocal = isLocal
        if (r.state == State.UNKNOWN) { r.opening = mutableListOf(); r.openingOver = false; r.ended = null }
    }

    /** A relay of the opening page has neither answered nor failed. */
    val isOpening: Boolean get() = relays.values.any { it.isOpening }

    /** Halfway through a page: what came are its newest posts, with more to follow under them. */
    val isReceiving: Boolean
        get() = relays.values.any { r -> (r.isOpening && r.opening!!.isNotEmpty()) || r.round?.times?.isNotEmpty() == true }

    /** Its socket was refused or dropped. The stream asks again on a new one, so a late answer still counts.
     * Not [sent]: nothing could be asked of it. */
    fun openingFailed(key: String, sent: Boolean = true) {
        val r = relays[key] ?: return
        val opening = r.opening ?: return
        opening.clear()
        if (!r.openingOver) r.ended = if (sent) Ended.MISSED else Ended.UNSENT
        r.openingOver = true
    }

    /**
     * EOSE of the opening page. [others]: posts that may have taken places in
     * its page without counting here (the Tagged list's own-author posts).
     */
    fun openingAnswered(key: String, others: Int = 0) {
        val r = relays.getOrPut(key) { Relay().apply { opening = mutableListOf() } }
        val times = r.opening ?: return
        r.opening = null
        if (r.state != State.UNKNOWN) return
        r.ended = Ended.ANSWERED
        val oldest = times.minOrNull()
        if (others > 0 && times.size < pageLimit && times.size + others >= pageLimit) {
            // Perhaps a full page: not its end. With no post to go by it stays unknown.
            if (oldest != null) { r.state = State.OPEN; r.until = oldest }
            return
        }
        settle(r, Long.MAX_VALUE, times, finished = true)
    }

    /** Time is up for the opening page: who said nothing missed it. */
    fun endOpening() = relays.values.forEach { if (it.isOpening) { it.openingOver = true; it.ended = Ended.MISSED } }

    // ── Someone other than a relay to wait for ──

    /** Nothing is complete until [key] (the engine, a relay list being looked up) is heard from. */
    fun waitsFor(key: String) { relays.getOrPut(key) { Relay() } }

    fun forget(key: String) { relays.remove(key) }

    // ── The engine ──
    // It pages relays by itself, some of which the app has no connection to. Each is in the book beside the app's own.

    /** The engine still has something to page, or hasn't said yet. */
    val engineHasMore: Boolean get() = relays.any { (key, r) -> (r.byEngine || key == ENGINE) && r.isWaitedFor }

    /** The engine is asked from the top again: what it said of its relays was about its last scroll. */
    fun engineStartsOver() = relays.values.forEach { it.reported = null }

    /** The engine said nothing. Not [sent]: it isn't running, which says nothing about its relays, so they hold the list. */
    fun engineMissed(sent: Boolean = true) = relays.forEach { (key, r) ->
        if ((r.byEngine || key == ENGINE) && r.isWaitedFor) r.ended = if (sent || r.url == null) Ended.MISSED else Ended.UNSENT
    }

    /**
     * Where the engine says each of its relays is, once every post it
     * brought is in the list. [asked]: the top of its scroll. An answer with
     * neither relays, [floor] nor [done] (an engine that can't say) proves
     * nothing, so it lets nothing on.
     */
    fun applyEngine(rows: List<EngineCursor>, floor: Long?, done: Boolean, asked: Long) {
        if (rows.isEmpty()) {
            when {
                floor != null -> applyRow(ENGINE, EngineCursor(ENGINE, floor, done = false), asked)
                // No relay to ask, or none with more: the app's own decide.
                done -> relays.getOrPut(ENGINE) { Relay(byEngine = true) }.state = State.EXHAUSTED
                else -> engineMissed()
            }
            return
        }
        forget(ENGINE)
        for (row in rows) {
            val key = LookupSocketPool.relayKey(row.relay)
            // The app gets through to it: its own cursor there says enough.
            val own = relays[key]?.state
            if (own == State.OPEN || own == State.EXHAUSTED) forget(ENGINE_ROW + key) else applyRow(ENGINE_ROW + key, row, asked)
        }
    }

    private fun applyRow(key: String, row: EngineCursor, asked: Long) {
        val r = relays[key]?.takeIf { it.byEngine } ?: Relay(byEngine = true).also { relays[key] = it }
        r.url = row.relay
        val moved = row.done || row.until != (r.reported ?: asked)
        r.reported = if (row.done) null else row.until
        if (r.state == State.EXHAUSTED) return // listed again without being asked
        r.ended = if (moved) Ended.ANSWERED else Ended.MISSED
        if (row.done) { if (r.state != State.ASIDE) r.state = State.EXHAUSTED } else if (moved) r.open(row.until, short = false)
    }

    // ── A page of older posts ──

    /**
     * Opens [key]'s round and gives the `until` to ask it from: its own
     * cursor, or [now] when nothing is known of it (from the oldest post,
     * everything it holds between would be skipped, iOS #3497). Null when it
     * has nothing older. [again]: this phone's own relay, read again from
     * here for what the engine stored since, whatever it had sent before.
     */
    fun ask(key: String, now: Long, witness: Boolean = false, again: Long? = null): Long? {
        val r = relays.getOrPut(key) { Relay() }
        val until = when {
            witness -> now
            r.state == State.UNKNOWN -> now
            r.isLocal && r.state == State.ASIDE -> again ?: now
            r.isLocal && again != null -> if (r.state == State.OPEN) maxOf(r.until, again) else again
            r.state == State.OPEN -> r.until
            else -> return null
        }
        r.opening = null
        r.ended = null
        r.round = Round(until, witness)
        return until
    }

    fun isLocal(key: String): Boolean = relays[key]?.isLocal == true

    fun inRound(key: String): Boolean = relays[key]?.round != null

    val isAsking: Boolean get() = relays.values.any { it.round != null }

    /** [key] sent a post of this list. One outside a page (the open REQ brings new posts) says nothing about its reach. */
    fun seen(key: String, createdAt: Long) {
        val r = relays[key] ?: return
        (r.round?.times ?: r.opening)?.add(createdAt)
    }

    /** EOSE of an older page. */
    fun answered(key: String) = end(key, finished = true)

    /** An older page [key] refused or never finished; what it did send counts. */
    fun missed(key: String) = end(key, finished = false)

    /** The page never went out to [key]. */
    fun unsent(key: String) { relays[key]?.let { if (it.round != null) { it.round = null; it.ended = Ended.UNSENT } } }

    /** Time is up for every relay still asked; -> which. */
    fun endRounds(): List<String> = relays.filterValues { it.round != null }.keys.toList().onEach(::missed)

    private fun end(key: String, finished: Boolean) {
        val r = relays[key] ?: return
        val round = r.round ?: return
        r.round = null
        if (round.witness) { r.ended = if (finished) Ended.ANSWERED else Ended.MISSED; return }
        settle(r, round.from, round.times, finished)
    }

    /** Where a page of [times], asked from [from], leaves [r]. */
    private fun settle(r: Relay, from: Long, times: List<Long>, finished: Boolean) {
        val page = times.filter { it <= from }.sortedDescending()
        val oldest = page.lastOrNull()
        r.ended = Ended.ANSWERED
        when {
            // Full: there may be more under its last post. All from the second it was asked from: step past it, or it loops.
            page.size >= pageLimit -> r.open(page[pageLimit - 1].let { if (it < from) it else from - 1 }, short = false)
            // It doesn't heed `until`: no way down.
            finished && times.size >= pageLimit && (oldest == null || oldest >= from) -> r.ended = Ended.MISSED
            // This phone's own relay doesn't cap its pages.
            finished && r.isLocal -> r.state = State.EXHAUSTED
            // Short again after a short page: it caps its pages, so short says nothing.
            finished && oldest != null && oldest < from -> r.open(oldest, short = !r.short && times.size < pageLimit)
            finished -> r.state = State.EXHAUSTED
            // Cut short: on from what came.
            oldest != null && oldest < from -> r.open(oldest, short = false)
            else -> r.ended = Ended.MISSED
        }
    }

    private fun Relay.open(at: Long, short: Boolean) {
        if (state == State.ASIDE && !isLocal) return
        // Our own relay goes back up: the engine stores posts above where it was.
        until = if (state == State.OPEN && !isLocal) minOf(until, at) else at
        state = State.OPEN
        this.short = short
    }

    /** Relays only the engine pages, by address. */
    val engineOnly: List<String> get() = relays.filter { (key, r) -> r.byEngine && key != ENGINE && key.removePrefix(ENGINE_ROW) !in relays }.values.mapNotNull { it.url }

    /** The app's own relays on the network. */
    val appRelays: Set<String> get() = relays.filter { (key, r) -> !r.byEngine && !r.isLocal && key != ENGINE && key != OUTBOX }.keys.toSet()

    /** Relays still waited for that this page had no way to ask: gone from the stream. */
    fun missUnasked(asked: Set<String>) = relays.forEach { (key, r) ->
        if (r.isWaitedFor && !r.isLocal && !r.byEngine && key != ENGINE && r.ended == null && key !in asked) r.ended = Ended.UNSENT
    }

    /**
     * The page is over. A relay silent twice while others answered is set
     * aside; when nobody answered nobody is, and the list offers Try again.
     * This phone's own relays never are while the engine runs in them
     * ([localsRun]) or has relays in the book: what it stored there would be
     * passed over.
     */
    fun settleRound(localsRun: Boolean = true): Outcome {
        val network = relays.values.filter { !it.isLocal && it.ended != null }
        val someone = network.any { it.ended == Ended.ANSWERED }
        val localsHold = localsRun || relays.values.any { it.url != null }
        for (r in relays.values) {
            val ended = r.ended ?: continue
            r.ended = null
            r.silent = ended != Ended.ANSWERED
            r.unasked = ended == Ended.UNSENT
            if (ended == Ended.ANSWERED) r.misses = 0
            else if (ended == Ended.MISSED && someone && !(r.isLocal && localsHold) && ++r.misses >= 2 && r.state != State.EXHAUSTED) r.state = State.ASIDE
        }
        return if (network.isEmpty()) Outcome.NOTHING_ASKED else if (someone) Outcome.ANSWERED else Outcome.NO_ANSWER
    }

    /** A relay the list waits for said nothing when it was last asked. */
    val hasSilent: Boolean get() = relays.values.any { it.silent && it.isWaitedFor }

    /** The page went off screen: what is in flight ends without counting against anyone. */
    fun cancelRounds() = relays.values.forEach { it.round = null; it.opening = null; it.ended = null }

    /** A refresh: relays set aside get a fresh chance. */
    fun bringBackAside() = relays.values.forEach { if (it.state == State.ASIDE) { it.state = State.UNKNOWN; it.misses = 0 } }

    /** This phone's own relays are read down again from [until]: the engine may have stored posts there unseen. */
    fun rereadLocal(until: Long) = relays.values.forEach {
        if (it.isLocal && it.state != State.UNKNOWN) { it.state = State.OPEN; it.until = until; it.short = false }
    }

    /** Relays at or past [floor] have nothing more to say (see [ProfileCatchUp]). */
    fun finish(floor: Long) = relays.values.forEach { if (it.state == State.OPEN && it.until <= floor) it.state = State.EXHAUSTED }

    // ── Reading ──

    /** Posts older than this wait: the newest cursor among relays that may hold more. Null: nothing is held back. */
    val floor: Long? get() = relays.values.filter { it.holds }.maxOfOrNull { it.until }

    fun shows(createdAt: Long): Boolean = floor.let { it == null || createdAt >= it }

    /** Every relay has said something, one of them on the network, so [floor] can be trusted. */
    val isSettled: Boolean get() = relays.values.none { it.state == State.UNKNOWN } && relays.values.any { !it.isLocal }

    /** A relay that has said nothing yet couldn't even be asked. That can last, so nothing goes on under the posts shown meanwhile. */
    val isHeldUp: Boolean get() = relays.values.any { it.unasked && it.state == State.UNKNOWN }

    /** A relay may still hold older posts. */
    val hasMore: Boolean get() = relays.values.any { it.isWaitedFor }

    val isEmpty: Boolean get() = relays.isEmpty()

    /** Some relay on the network has answered. */
    val isHeard: Boolean get() = relays.values.any { !it.isLocal && (it.state == State.OPEN || it.state == State.EXHAUSTED) }

    /**
     * Only silent relays are left: is it them, or are we offline? A finished
     * one that is asked again tells.
     */
    fun witness(open: Collection<String>): String? {
        val left = relays.values.filter { !it.isLocal && it.isWaitedFor }
        if (left.isEmpty() || !left.all { it.silent || it.state == State.UNKNOWN }) return null
        return open.firstOrNull { key -> relays[key]?.let { !it.isLocal && it.state == State.EXHAUSTED } == true }
    }

    /** No word from outside, and nothing left to read here either. */
    fun nobodyAnswered(outcome: Outcome): Boolean = outcome == Outcome.NO_ANSWER ||
        (outcome == Outcome.NOTHING_ASKED && relays.values.none { it.isLocal && it.isWaitedFor })

    companion object {
        /** The `limit` of every profile notes page (NostrService.ProfileStream). */
        const val PAGE_LIMIT = 50
        /** Stands for the engine until it has said which relays it pages. */
        const val ENGINE = "engine"
        private const val ENGINE_ROW = "engine|"
        /** Stands for a person's own relays while their relay list is looked up. */
        const val OUTBOX = "outbox"
    }
}
