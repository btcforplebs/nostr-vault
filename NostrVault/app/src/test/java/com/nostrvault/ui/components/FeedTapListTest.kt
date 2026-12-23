package com.nostrvault.ui.components

import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.runtime.BroadcastFrameClock
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancel
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The whole tap on a small stand-in for the feed's LazyColumn: rows are laid
 * out from the first visible one down, one that leaves the screen is dropped
 * and keeps its last height, and the list stops at its ends. Frame for frame
 * the real [ThreadLineAnchor] drives it. Cases from Tron's review of #4095.
 */
class FeedTapListTest {
    private val clock = BroadcastFrameClock()
    private val scope = CoroutineScope(Dispatchers.Unconfined + clock + Job())
    private var now = 0L

    @After fun tearDown() { scope.cancel(); ScrollChrome.reset() }

    private inner class Feed(private val posts: List<Int>, var open: Int?) {
        val anchor = ThreadLineAnchor(scope, LazyListState()) { layout(it) }.also { it.viewportTop = TAP_LINE }
        private val slots = arrayOfNulls<LineSlot>(posts.size)
        private var first = 0
        private var firstTop = TAP_LINE

        private fun height(i: Int): Int {
            val slot = slots[i] ?: LineSlot().also {
                it.lineHeight = LINE; it.postHeight = posts[i]
                slots[i] = it
                anchor.attach("$i", it)
            }
            slot.height = slot.heightAt(slot.move?.openness ?: if (i == open) 1f else 0f)
            return slot.height
        }

        private fun drop(i: Int) { slots[i]?.let { anchor.detach("$i", it) }; slots[i] = null }

        /** One measure pass, scrolled by [by]; returns where the last row ends, or null while it is below. */
        fun layout(by: Float = 0f): Float? {
            firstTop -= by
            while (firstTop > 0f && first > 0) firstTop -= height(--first)
            if (first == 0 && firstTop > TAP_LINE) firstTop = TAP_LINE
            while (first < posts.size - 1 && firstTop + height(first) <= 0f) firstTop += height(first++)
            var end = place()
            // At the end: back down until the last row and the room fill the list.
            val short = SCREEN - (end + anchor.room)
            if (last == posts.size - 1 && short > 0f) {
                firstTop += short
                while (firstTop > 0f && first > 0) firstTop -= height(--first)
                if (first == 0 && firstTop > TAP_LINE) firstTop = TAP_LINE
                end = place()
            }
            for (i in posts.indices) if (i < first || i > last) drop(i)
            return end.takeIf { last == posts.size - 1 && it <= SCREEN }
        }

        private var last = 0

        private fun place(): Float {
            var y = firstTop
            var i = first
            while (i < posts.size && y < SCREEN) {
                val h = height(i)
                slots[i]!!.top = y
                y += h
                last = i++
            }
            return y
        }

        fun top(i: Int): Float = slots[i]!!.top

        fun fit(end: Float?) = open?.let { anchor.fitRoom("$it", rowsEnd = end, listEnd = SCREEN) }

        /** Taps [i] and gives its top on every frame until all is still. */
        fun tap(i: Int): List<Float> {
            anchor.lineTapped("$i", openId = open?.toString())
            open = i
            val tops = mutableListOf(top(i))
            repeat(80) {
                now += 16_000_000L
                clock.sendFrame(now)
                val end = layout()
                tops += top(i)
                fit(end)
            }
            assertTrue(!anchor.isMoving)
            layout()
            return tops + top(i)
        }
    }

    private fun assertRises(tops: List<Float>) =
        tops.zipWithNext().forEach { (a, b) -> assertTrue("$tops", b <= a + 1f) }

    @Test fun `the post lands on the line however far below the open one it was`() {
        for (below in 1..4) {
            val feed = Feed(List(40) { 450 }, open = 0)
            feed.layout()
            val tops = feed.tap(below)
            assertEquals("$below below", TAP_LINE, tops.last(), 1f)
            assertRises(tops)
        }
    }

    @Test fun `also when the open one is already half off the top`() {
        for (below in 1..4) {
            val feed = Feed(List(40) { 450 }, open = 0)
            feed.layout()
            feed.layout(by = 225f)
            assertEquals("$below below", TAP_LINE, feed.tap(below).last(), 1f)
        }
    }

    @Test fun `at the end of the feed the line never drops on its way up`() {
        // Ten rows, the last two a short post, open, and a taller one below it.
        val feed = Feed(List(8) { 300 } + listOf(160, 450), open = null)
        feed.layout()
        feed.layout(by = 5_000f)
        feed.tap(8)
        assertEquals(TAP_LINE, feed.top(8), 1f)
        val before = feed.anchor.room
        val tops = feed.tap(9)
        assertRises(tops)
        assertEquals(TAP_LINE, tops.last(), 1f)
        // Still, and nothing left over: the post and the room end where the list does.
        assertTrue(feed.anchor.room < before)
        assertEquals(SCREEN, TAP_LINE + 450 + feed.anchor.room, 1f)
    }

    private companion object {
        const val TAP_LINE = 120f
        const val SCREEN = 900f
        const val LINE = 90
    }
}
