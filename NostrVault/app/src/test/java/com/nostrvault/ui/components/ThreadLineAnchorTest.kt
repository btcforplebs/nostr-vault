package com.nostrvault.ui.components

import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.runtime.BroadcastFrameClock
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancel
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** A feed tap is one move: heights and bars on one spring, and a new tap takes over. */
class ThreadLineAnchorTest {
    private val clock = BroadcastFrameClock()
    private val scope = CoroutineScope(Dispatchers.Unconfined + clock + Job())
    private val anchor = ThreadLineAnchor(scope, LazyListState())
    private val a = slot(100f)
    private val b = slot(600f)
    private var now = 0L

    private fun slot(y: Float) = LineSlot().apply { top = y; height = 60; lineHeight = 60; postHeight = 460 }
    private fun frames(n: Int) = repeat(n) { now += 16_000_000L; clock.sendFrame(now) }

    init {
        anchor.attach("a", a)
        anchor.attach("b", b)
    }

    @After fun tearDown() { scope.cancel(); ScrollChrome.reset() }

    @Test fun `the tapped line opens, the open one closes, and the bars come back, together`() {
        ScrollChrome.carry(1f)
        anchor.lineTapped("b", openId = "a")
        assertEquals(0f, b.move!!.openness, 0f)
        assertEquals(1f, a.move!!.openness, 0f)
        frames(6)
        val p = b.move!!.openness
        assertTrue("$p", p > 0.05f && p < 0.95f)
        assertEquals(1f - p, a.move!!.openness, 0.001f)
        assertEquals(1f - p, ScrollChrome.progress, 0.001f)
        frames(120)
        assertFalse(anchor.isMoving)
        assertNull(a.move)
        assertNull(b.move)
        assertEquals(0f, ScrollChrome.progress, 0f)
    }

    @Test fun `it settles about as fast as iPhone's`() {
        anchor.lineTapped("a", openId = null)
        frames(2 + 28) // 0.45 s
        assertTrue("${a.move?.openness}", (a.move?.openness ?: 1f) > 0.99f)
    }

    @Test fun `a second tap elsewhere starts from what is on screen`() {
        anchor.lineTapped("a", openId = null)
        frames(6)
        val at = a.move!!.openness
        anchor.lineTapped("b", openId = "a")
        assertTrue(anchor.isMoving)
        assertEquals(at, a.move!!.openness, 0f)
        frames(120)
        assertNull(a.move)
        assertFalse(anchor.isMoving)
    }

    @Test fun `a finger takes the bars and the line still opens`() {
        ScrollChrome.carry(1f)
        anchor.lineTapped("a", openId = null)
        frames(6)
        ScrollChrome.drag(5f, 100f)
        val held = ScrollChrome.progress
        frames(3)
        assertEquals(held, ScrollChrome.progress, 0f)
        assertNotNull(a.move)
        frames(120)
        assertFalse(anchor.isMoving)
    }

    @Test fun `leaving the screen mid-move leaves nothing half open`() {
        anchor.lineTapped("a", openId = null)
        frames(4)
        scope.cancel()
        assertNull(a.move)
        assertFalse(anchor.isMoving)
    }

    @Test fun `the scroll covers what a closing line above gives up`() {
        // At 600, bound for 120, half way: 360. The line above is about to lose 200.
        assertEquals(40f, ThreadLineAnchor.scrollFor(600f - 200f, start = 600f, end = 120f, p = 0.5f), 0.001f)
        // On the line: nothing left to do.
        assertEquals(0f, ThreadLineAnchor.scrollFor(120f, start = 600f, end = 120f, p = 1f), 0.001f)
    }

    // The tap line is at 100, the list ends at 1000: 900 px to fill.

    @Test fun `near the end there is only the room the open post needs`() {
        anchor.viewportTop = 100f
        anchor.fitRoom("b", rowsEnd = 800f, listEnd = 1000f) // 200 from the line down
        assertEquals(700, anchor.room)
    }

    @Test fun `with enough rows below there is none`() {
        anchor.viewportTop = 100f
        anchor.fitRoom("b", rowsEnd = 1500f, listEnd = 1000f)
        assertEquals(0, anchor.room)
        // The last row is somewhere below the screen: at most the way to the line.
        anchor.fitRoom("b", rowsEnd = null, listEnd = 1000f)
        assertEquals(500, anchor.room)
    }

    @Test fun `during a move it already counts the final heights, so none is left over`() {
        anchor.viewportTop = 100f
        anchor.lineTapped("b", openId = null)
        frames(3)
        anchor.fitRoom("b", rowsEnd = 800f, listEnd = 1000f)
        // b goes from 60 to 460 tall.
        assertEquals(300, anchor.room)
        b.height = 460
        frames(120)
        anchor.fitRoom("b", rowsEnd = 1200f, listEnd = 1000f)
        assertEquals(300, anchor.room)
    }

    @Test fun `an open post off screen keeps the room as it was`() {
        anchor.viewportTop = 100f
        anchor.fitRoom("b", rowsEnd = 800f, listEnd = 1000f)
        anchor.detach("b", b)
        anchor.fitRoom("b", rowsEnd = 300f, listEnd = 1000f)
        assertEquals(700, anchor.room)
    }
}
