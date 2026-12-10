package com.nostrvault.service

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class FeedScrollBackTest {
    private val limit = FeedScrollBack.PAGE_LIMIT
    private val week = 1_000_000L - 7 * 86_400

    /** relay.primal.net: 500 notes reached 14 h of the week. Its next page starts at its own oldest note. */
    @Test
    fun `a cut page goes on from its own oldest note`() {
        val oldest = 1_000_000L - 14 * 3_600
        assertEquals(oldest, FeedScrollBack.nextUntil(limit, oldest, limit, week, Long.MAX_VALUE))
    }

    @Test
    fun `a page that was not cut or reached the start is done`() {
        assertNull("all it had", FeedScrollBack.nextUntil(37, 999_000L, limit, week, Long.MAX_VALUE))
        assertNull("nothing", FeedScrollBack.nextUntil(0, null, limit, week, Long.MAX_VALUE))
        assertNull("reached the start", FeedScrollBack.nextUntil(limit, week, limit, week, Long.MAX_VALUE))
    }

    /** A relay that caps its pages at 100 or more still counts as cut. */
    @Test
    fun `a relay capping its pages below the limit is still paged`() {
        assertEquals(999_000L, FeedScrollBack.nextUntil(100, 999_000L, limit, week, Long.MAX_VALUE))
        assertEquals(999_000L, FeedScrollBack.nextUntil(250, 999_000L, limit, week, Long.MAX_VALUE))
        assertNull(FeedScrollBack.nextUntil(99, 999_000L, limit, week, Long.MAX_VALUE))
    }

    /** A full page all in one second would ask the same page forever: step past that second. */
    @Test
    fun `a full page in one second steps past it`() {
        assertEquals(899_999L, FeedScrollBack.nextUntil(limit, 900_000L, limit, week, 900_000L))
    }

    @Test
    fun `the tally counts each note to its slice and advance keeps only the cut ones`() {
        val lanes = listOf(
            FeedScrollBack.Lane(listOf("a", "b"), Long.MAX_VALUE),
            FeedScrollBack.Lane(listOf("c"), Long.MAX_VALUE),
        )
        val tally = FeedScrollBack.Tally(lanes.map { it.authors })
        repeat(limit) { tally.add(if (it % 2 == 0) "a" else "b", 990_000L + it) }
        repeat(10) { tally.add("c", 950_000L + it) }
        tally.add("stranger", 1L)
        assertEquals(limit + 10, tally.total())
        val next = FeedScrollBack.advance(lanes, tally, limit, week)
        assertEquals(990_000L, next[0].until)
        assertNull(next[1].until)
    }

    @Test
    fun `fill filters ask each open slice from its own point down to the start`() {
        val filters = FeedScrollBack.filters(
            "1,6",
            listOf(
                FeedScrollBack.Lane(listOf("a"), 990_000L),
                FeedScrollBack.Lane(listOf("b"), null),
            ),
            week,
        )
        assertEquals(1, filters.size)
        val f = filters[0]
        assertTrue(f, "\"authors\":[\"a\"]" in f && "\"until\":990000" in f && "\"since\":$week" in f && "\"limit\":$limit" in f)
    }

    /**
     * The hole, end to end: a busy relay cut at 14 h while a quiet one
     * reached the week's start. Paging the busy relay from its own point
     * brings back every note of the week, where paging from the oldest note
     * on screen (the quiet relay's, a week back) brought none.
     */
    @Test
    fun `paging from each relay's own point leaves no hole`() {
        val now = 1_000_000L
        // One note every 10 minutes for a week on the busy relay.
        val busy = (0 until 7 * 144).map { now - it * 600L }
        var lanes = listOf(FeedScrollBack.Lane(listOf("a"), Long.MAX_VALUE))
        val got = HashSet<Long>()
        var pages = 0
        while (lanes.isNotEmpty() && pages < FeedScrollBack.MAX_PAGES) {
            val until = lanes[0].until!!
            val page = busy.filter { it <= until && it >= week }.take(100)
            val tally = FeedScrollBack.Tally(lanes.map { it.authors })
            page.forEach { tally.add("a", it); got.add(it) }
            lanes = FeedScrollBack.advance(lanes, tally, 100, week).filter { it.until != null }
            pages++
        }
        assertEquals(busy.count { it >= week }, got.size)
    }

    @Test
    fun scopeKeyIgnoresOnlySince() {
        val a = listOf("{\"kinds\":[1],\"authors\":[\"aa\"],\"since\":100,\"limit\":500}")
        val b = listOf("{\"kinds\":[1],\"authors\":[\"aa\"],\"since\":90,\"limit\":500}")
        val c = listOf("{\"kinds\":[1],\"authors\":[\"aa\",\"bb\"],\"since\":100,\"limit\":500}")
        assertEquals(FeedScrollBack.scopeKey("feed-following", a), FeedScrollBack.scopeKey("feed-following", b))
        assertTrue(FeedScrollBack.scopeKey("feed-following", a) != FeedScrollBack.scopeKey("feed-following", c))
        assertTrue(FeedScrollBack.scopeKey("feed-following", a) != FeedScrollBack.scopeKey("feed-global", a))
    }

    @Test
    fun reachedIsTheHighestOpenLane() {
        val target = 1_000L
        assertEquals(target, FeedScrollBack.reached(emptyList(), target))
        val open = listOf(FeedScrollBack.Lane(listOf("a"), 5_000), FeedScrollBack.Lane(listOf("b"), 3_000))
        // Lane a still has 1,000..5,000 to ask: the window can only move to 5,000.
        assertEquals(5_000L, FeedScrollBack.reached(open, target))
    }
}
