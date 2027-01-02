package com.nostrvault.service

import android.util.Log
import com.nostrvault.data.model.FeedMode
import com.nostrvault.data.remote.LookupSocketPool
import com.nostrvault.data.remote.WebSocketClient
import com.nostrvault.service.FeedService.Companion.NOTE_FETCH_TIMEOUT_MS
import com.nostrvault.service.FeedService.Companion.TAG
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

/**
 * The feed's side of [FeedScrollBack]: counts each relay's first page per
 * slice of authors, pages the cut slices down to the window's start, and
 * pages older notes a time window at a time instead of from the oldest note
 * on screen.
 */
internal class FeedScrollBackState {
    /** A relay's open primary page: until its EOSE, each note is counted to its lane. */
    class PrimaryPage(
        val subId: String,
        val lanes: List<FeedScrollBack.Lane>,
        val target: Long,
        val kinds: String,
        val epoch: Int,
        val mode: FeedMode,
    ) {
        val tally = FeedScrollBack.Tally(lanes.map { it.authors })
    }

    /** Relay → its primary page still waiting for EOSE. */
    val primaryPages = ConcurrentHashMap<String, PrimaryPage>()

    /** Relay → its fill running now; a new primary REQ on the relay cancels it. */
    val fills = ConcurrentHashMap<String, Job>()

    /** Relay → [FeedScrollBack.scopeKey] of the primary REQ it was last sent. */
    val sentScope = ConcurrentHashMap<String, String>()

    /**
     * Relay → the follows its last primary REQ was built from ([FollowRollbackResend]): a failed follow's rollback
     * re-sends only when a relay's REQ was built without someone the rollback brings back.
     */
    val sentFollows = ConcurrentHashMap<String, Set<String>>()

    /**
     * Fill page subIds in flight → the mode they page. A feed-fill EVENT whose
     * subId isn't here for the current mode is dropped by the accumulator: a
     * page still landing after Following → Global would pour follows' notes
     * into Global.
     */
    val activeFillSubs = ConcurrentHashMap<String, FeedMode>()

    /** Stops every fill and forgets every page: mode switch, reload, account switch. */
    fun stopAll() {
        fills.values.forEach { it.cancel() }
        fills.clear()
        primaryPages.clear()
        activeFillSubs.clear()
        sentScope.clear()
        sentFollows.clear()
        windowBottom = null
        stepSec = STEP_START_SEC
    }

    /** Where Following's older pages have reached, for the feed epoch it was set in. */
    @Volatile var windowBottom: Pair<Int, Long>? = null

    /** How far back one older page asks; grows when a page brings little. */
    @Volatile var stepSec: Long = STEP_START_SEC

    companion object {
        const val FILL_SUB_PREFIX = "feed-fill-"
        const val STEP_START_SEC = 24 * 3_600L
        const val STEP_MIN_SEC = 6 * 3_600L
        const val STEP_MAX_SEC = 30 * 24 * 3_600L
        /** An older page bringing fewer notes than this doubles the next step. */
        const val STEP_FEW_NOTES = 30
        /** An older page bringing more than this halves the next step. */
        const val STEP_MANY_NOTES = 600
        /** The longest one older page may take over all relays. */
        const val OLDER_PAGE_TIMEOUT_MS = 30_000L
    }
}

/**
 * The primary REQ [filters] just went to [relayUrl] under [subId], from
 * [since]. In a follow-set feed each of its filters becomes a lane, counted
 * until the relay's EOSE ([observeScrollBackMessage]). Any fill still running
 * on the relay stops: the new REQ starts over.
 *
 * [fill] false (a follow-set re-send) changes nothing here: a fill already
 * running keeps going and an open page keeps counting. The re-send reuses the
 * subId and asks from further back, so the page's count can only grow; the
 * old code here cancelled the resume fill whenever contacts landed after the
 * relay connected (Tron, #3465 M1).
 */
internal fun FeedService.startPrimaryScrollBack(
    relayUrl: String,
    subId: String,
    filters: List<String>,
    since: Long?,
    fill: Boolean = true,
) {
    if (!fill) return
    scrollBack.fills.remove(relayUrl)?.cancel()
    if (!isFollowSetMode() || since == null) {
        scrollBack.primaryPages.remove(relayUrl)
        return
    }
    val lanes = filters.map(FeedAuthorChunks::authorsOf).filter { it.isNotEmpty() }
        .map { FeedScrollBack.Lane(it, Long.MAX_VALUE) }
    if (lanes.isEmpty()) {
        scrollBack.primaryPages.remove(relayUrl)
        return
    }
    scrollBack.primaryPages[relayUrl] =
        FeedScrollBackState.PrimaryPage(subId, lanes, since, primaryFeedKinds(), feedEpoch, _feedMode.value)
}

/**
 * Every message on a feed socket, in arrival order (the socket's own
 * collector calls this before handing the message on). Cheap while the relay
 * has no open primary page. At the page's EOSE, the cut lanes are paged
 * down to the window's start.
 */
internal fun FeedService.observeScrollBackMessage(msg: String, relayUrl: String) {
    val page = scrollBack.primaryPages[relayUrl] ?: return
    val route = LookupSocketPool.route(msg) ?: return
    if (route.second != page.subId) return
    when (route.first) {
        "EVENT" -> tallyEvent(msg, page.tally)
        "EOSE", "CLOSED" -> {
            if (!scrollBack.primaryPages.remove(relayUrl, page)) return
            if (route.first == "CLOSED" || page.epoch != feedEpoch || page.mode != _feedMode.value) return
            val open = FeedScrollBack.advance(page.lanes, page.tally, FeedScrollBack.PAGE_LIMIT, page.target)
                .filter { it.until != null }
            if (open.isEmpty()) return
            val job = scope.launch(Dispatchers.IO) {
                val got = fillRelay(relayUrl, open, page.target, page.kinds, page.epoch, page.mode)
                Log.i(TAG, "Feed fill $relayUrl: ${open.size} cut lanes, $got notes")
            }
            scrollBack.fills.put(relayUrl, job)?.cancel()
            job.invokeOnCompletion { scrollBack.fills.remove(relayUrl, job) }
        }
    }
}

private fun FeedService.tallyEvent(msg: String, tally: FeedScrollBack.Tally) {
    try {
        val event = json.parseToJsonElement(msg).jsonArray.getOrNull(2) as? JsonObject ?: return
        val pubkey = event["pubkey"]?.jsonPrimitive?.contentOrNull ?: return
        val createdAt = event["created_at"]?.jsonPrimitive?.longOrNull ?: return
        tally.add(pubkey, createdAt)
    } catch (_: Exception) {
    }
}

/** The feed's collector saw a fill page end on a feed socket. */
internal fun FeedService.endFillSubscription(subId: String) {
    if (subId.startsWith(FeedScrollBackState.FILL_SUB_PREFIX)) scrollBack.activeFillSubs.remove(subId)
}

/** False for a fill page's EVENT that no running fill of the current mode asked for. */
internal fun FeedService.isLiveFillSubscription(subId: String): Boolean =
    !subId.startsWith(FeedScrollBackState.FILL_SUB_PREFIX) || scrollBack.activeFillSubs[subId] == _feedMode.value

/**
 * Pages [lanes] on [relayUrl] from each one's own point down to [target],
 * one REQ per page carrying every open lane, until none is cut, the pages run
 * out, a page doesn't finish, or the feed changed. Notes go to the feed as any
 * other; returns how many came (dupes included). After each page that
 * finished, [onReached] gets the point every lane has been asked down to
 * ([FeedScrollBack.reached]).
 */
internal suspend fun FeedService.fillRelay(
    relayUrl: String,
    lanes: List<FeedScrollBack.Lane>,
    target: Long,
    kinds: String,
    epoch: Int,
    mode: FeedMode,
    onReached: (Long) -> Unit = {},
): Int {
    var open = lanes.filter { it.until != null }
    var total = 0
    repeat(FeedScrollBack.MAX_PAGES) {
        if (open.isEmpty() || epoch != feedEpoch || _feedMode.value != mode) return total
        val filters = FeedScrollBack.filters(kinds, open, target)
        if (filters.isEmpty()) return total
        // filters() drops a lane whose start is already under the target: keep the two in step.
        open = open.filter { it.until != null && it.until >= target && it.authors.isNotEmpty() }
        val tally = FeedScrollBack.Tally(open.map { it.authors })
        val subId = FeedScrollBackState.FILL_SUB_PREFIX + UUID.randomUUID().toString().take(8)
        scrollBack.activeFillSubs[subId] = mode
        val finished = askScrollBackPage(relayUrl, subId, filters, epoch, tally)
        total += tally.total()
        if (!finished) {
            Log.i(TAG, "Feed fill $relayUrl: page did not finish, ${open.size} lanes left")
            return total
        }
        open = FeedScrollBack.advance(open, tally, FeedScrollBack.PAGE_LIMIT, target).filter { it.until != null }
        onReached(FeedScrollBack.reached(open, target))
    }
    if (open.isNotEmpty()) Log.i(TAG, "Feed fill $relayUrl: page cap hit, ${open.size} lanes left")
    return total
}

/**
 * One fill page on [relayUrl]: on its live feed socket when there is one
 * (that socket's collector already feeds the accumulator), else on the pooled
 * lookup socket. Counts each note to [tally] in arrival order. True when the
 * relay ended the page (EOSE or CLOSED) in time.
 */
private suspend fun FeedService.askScrollBackPage(
    relayUrl: String,
    subId: String,
    filters: List<String>,
    epoch: Int,
    tally: FeedScrollBack.Tally,
): Boolean {
    var ended = false
    val feedClient = feedClients[relayUrl]
        ?.takeIf { it.connectionState.value == WebSocketClient.ConnectionState.CONNECTED }
    if (feedClient != null) {
        // On a feed socket the feed's own collector takes the notes, maybe
        // after this one saw the EOSE: it drops the subId at the page's own
        // EOSE/CLOSED ([endFillSubscription]), else a reset or switch does.
        askOnFeedClient(feedClient, subId, filters) { msg ->
            val route = LookupSocketPool.route(msg)
            if (route != null && route.second == subId) {
                when (route.first) {
                    "EVENT" -> tallyEvent(msg, tally)
                    "EOSE", "CLOSED" -> ended = true
                }
            }
        }
        return ended
    }
    val outcome = try {
        lookupPool.query(relayUrl, subId, filters, NOTE_FETCH_TIMEOUT_MS) { msg ->
            if (LookupSocketPool.route(msg)?.first == "EVENT") tallyEvent(msg, tally)
            processAccumulatorMessage(msg, relayUrl, epoch)
        }
    } finally {
        // The pool hands every message over inline: nothing of this page comes later.
        scrollBack.activeFillSubs.remove(subId)
    }
    return outcome == LookupSocketPool.Outcome.EOSE || outcome == LookupSocketPool.Outcome.CLOSED
}

/**
 * Following's older page: every feed relay, each slice of the follow list,
 * from where the last page reached (or the oldest note on screen) back one
 * step, paged until each slice on each relay reaches the step's start. The
 * old page asked every relay for 100 notes under the oldest note on screen,
 * so a busy relay's notes above it were never asked for.
 */
internal suspend fun FeedService.loadOlderFollowing(oldestOnScreenSec: Long, epoch: Int) {
    val state = scrollBack
    val bottom = state.windowBottom?.takeIf { it.first == epoch }?.second ?: oldestOnScreenSec
    val target = bottom - state.stepSec
    val mode = _feedMode.value
    val kinds = primaryFeedKinds()
    // The relays the live feed holds sockets to, as they are: rebuilding the
    // plan here would change which follows a relay is asked for under its live REQ.
    val relays = (feedClients.keys + outboxPlan.keys).distinct().ifEmpty { feedRelayUrlsWithOutbox() }
    // Relay → how far down every slice on it has been asked. A relay that
    // finished no page (down, slow, timed out) isn't here: asking it again
    // next page would not help, and waiting on it would stall the window.
    val reached = ConcurrentHashMap<String, Long>()
    withTimeoutOrNull(FeedScrollBackState.OLDER_PAGE_TIMEOUT_MS) {
        coroutineScope {
            relays.map { relayUrl ->
                async(Dispatchers.IO) {
                    val lanes = followAuthors(relayUrl).chunked(FeedAuthorChunks.MAX_AUTHORS)
                        .map { FeedScrollBack.Lane(it, bottom) }
                    if (lanes.isNotEmpty()) {
                        fillRelay(relayUrl, lanes, target, kinds, epoch, mode) { reached[relayUrl] = it }
                    }
                }
            }.awaitAll()
        }
    }
    if (epoch != feedEpoch || _feedMode.value != mode) return
    // The window moves only as far as every relay that answered got: a relay
    // cut off by the timeout or the page cap starts the next page where it
    // stopped, so no span is skipped (Tron, #3465 M2).
    val newBottom = reached.values.maxOrNull()?.coerceIn(target, bottom) ?: bottom
    state.windowBottom = epoch to newBottom
    flushAccumulator()
    // The merge runs on its own worker; give it a moment before counting.
    delay(500)
    val got = _notes.value.count { it.createdAt.time / 1000 in newBottom until bottom }
    state.stepSec = when {
        got < FeedScrollBackState.STEP_FEW_NOTES -> minOf(state.stepSec * 2, FeedScrollBackState.STEP_MAX_SEC)
        got > FeedScrollBackState.STEP_MANY_NOTES -> maxOf(state.stepSec / 2, FeedScrollBackState.STEP_MIN_SEC)
        else -> state.stepSec
    }
    Log.i(TAG, "Feed older page: ${relays.size} relays (${reached.size} answered), $got notes from ${bottom - newBottom}s back")
}
