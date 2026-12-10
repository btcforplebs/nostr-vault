package com.nostrvault.service

/**
 * A scroll-back point per relay and per slice of the follow list.
 *
 * Each relay answers a feed REQ with at most `limit` notes per filter, newest
 * first. A busy relay reaches that limit long before the window's start
 * (relay.primal.net: 500 notes reached back 14 h of a 7-day window, measured
 * 2026-12-10), while a quiet one reaches the start. The feed used to page
 * from the oldest note on screen, which came from a quiet relay, so the span
 * between where a busy relay stopped and the window's start was never asked
 * again. Overnight, the resume REQ (`since` = newest cached note) lost its
 * middle the same way.
 *
 * Now each slice of authors on each relay ([Lane]) keeps its own point: when
 * its page was cut (as many notes as a relay sends in one page), the next page
 * asks that relay for that slice from its own oldest note, down to the
 * window's start ([target]). RESEARCH/NV_FOLLOWING_GAPS_ANDROID_2026_12_10.md.
 */
internal object FeedScrollBack {
    /** Notes per filter per page. */
    const val PAGE_LIMIT = 500

    /** Pages per relay per fill, so a runaway relay can't page forever. */
    const val MAX_PAGES = 12

    /**
     * Fewest notes a relay sends in one page when it has more. Some relays cap
     * `limit` below what was asked (often at 100 or more), so a page this full
     * is treated as cut even when it is short of [PAGE_LIMIT].
     */
    const val RELAY_CAP_FLOOR = 100

    /**
     * One slice of the authors on one relay, and where its next page starts
     * (null: done). The first page, which had no `until`, is [Long.MAX_VALUE].
     */
    data class Lane(val authors: List<String>, val until: Long?)

    /**
     * Where [lane]'s next page starts, or null when the relay has nothing more
     * for it above [target]: the page was not cut, or reached [target].
     * [count] and [oldest] are what the last page brought for the lane (every
     * note, dupes included); [pageUntil] is where that page started (null for
     * the first page, [Long.MAX_VALUE]).
     */
    fun nextUntil(count: Int, oldest: Long?, limit: Int, target: Long, pageUntil: Long): Long? {
        if (oldest == null || count <= 0) return null
        if (count < minOf(limit, RELAY_CAP_FLOOR)) return null
        if (oldest <= target) return null
        // From the oldest note itself: a cut can fall inside one second, and
        // its other notes come again (dupes are dropped). A full page all in
        // one second would ask the same page forever, so step past it.
        return if (oldest >= pageUntil) oldest - 1 else oldest
    }

    /** The REQ filters for [lanes] still open (until != null). */
    fun filters(kinds: String, lanes: List<Lane>, target: Long, limit: Int = PAGE_LIMIT): List<String> =
        lanes.mapNotNull { lane ->
            val until = lane.until ?: return@mapNotNull null
            if (lane.authors.isEmpty() || until < target) return@mapNotNull null
            val authors = lane.authors.joinToString(",") { "\"$it\"" }
            "{\"kinds\":[$kinds],\"authors\":[$authors],\"since\":$target,\"until\":$until,\"limit\":$limit}"
        }

    /**
     * Counts what one page brings for each lane. Authors don't repeat across
     * lanes of one REQ, so each note belongs to one lane. Thread-safe.
     */
    class Tally(val lanes: List<List<String>>) {
        private val laneOf = HashMap<String, Int>().also { map ->
            lanes.forEachIndexed { i, authors -> authors.forEach { map.putIfAbsent(it, i) } }
        }
        private val counts = IntArray(lanes.size)
        private val oldest = LongArray(lanes.size) { Long.MAX_VALUE }

        @Synchronized
        fun add(pubkey: String, createdAt: Long) {
            val i = laneOf[pubkey] ?: return
            counts[i]++
            if (createdAt < oldest[i]) oldest[i] = createdAt
        }

        @Synchronized
        fun count(lane: Int): Int = counts[lane]

        @Synchronized
        fun oldest(lane: Int): Long? = oldest[lane].takeIf { counts[lane] > 0 }

        @Synchronized
        fun total(): Int = counts.sum()
    }

    private val SINCE = Regex("\"since\":\\d+")

    /**
     * What a primary REQ asks for with every `since` taken out: two REQs with
     * the same key differ only in where they start.
     */
    fun scopeKey(subId: String, filters: List<String>): String =
        subId + "|" + filters.joinToString("|") { SINCE.replace(it, "") }

    /**
     * How far down every lane in [open] has been asked: everything above the
     * highest open lane's next start has been asked for every lane. [target]
     * when none is open.
     */
    fun reached(open: List<Lane>, target: Long): Long =
        open.mapNotNull { it.until }.maxOrNull()?.coerceAtLeast(target) ?: target

    /** The lanes after a page: each one's next start, from what [tally] counted. */
    fun advance(lanes: List<Lane>, tally: Tally, limit: Int, target: Long): List<Lane> =
        lanes.mapIndexed { i, lane ->
            lane.copy(until = lane.until?.let { nextUntil(tally.count(i), tally.oldest(i), limit, target, it) })
        }
}
