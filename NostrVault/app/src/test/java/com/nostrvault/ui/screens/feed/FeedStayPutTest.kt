package com.nostrvault.ui.screens.feed

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** The Feed never moves the reader on its own (Logen 2026-11-04; iOS FeedStayPutTests). */
class FeedStayPutTest {
    @Test fun `auto-load goes in wherever the reader is`() {
        assertTrue(FeedStayPut.autoLoads(enabled = true, waiting = 3, isLoading = false, postOpen = false))
        assertFalse(FeedStayPut.autoLoads(enabled = false, waiting = 3, isLoading = false, postOpen = false))
        assertFalse(FeedStayPut.autoLoads(enabled = true, waiting = 0, isLoading = false, postOpen = false))
        assertFalse("not during a load", FeedStayPut.autoLoads(enabled = true, waiting = 3, isLoading = true, postOpen = false))
        assertFalse("not over a tapped post", FeedStayPut.autoLoads(enabled = true, waiting = 3, isLoading = false, postOpen = true))
    }

    @Test fun `new posts pill - top and scrolled, auto-load on and off`() {
        fun pill(autoLoad: Boolean, atTop: Boolean, postShown: Boolean) =
            FeedStayPut.showsNewPostsPill(pillSetting = true, autoLoad = autoLoad, waiting = 3, isAtTop = atTop, postShown = postShown)
        // top + on: never, even over a tapped post; they just land.
        assertFalse(pill(autoLoad = true, atTop = true, postShown = false))
        assertFalse(pill(autoLoad = true, atTop = true, postShown = true))
        // top + off: as today.
        assertTrue(pill(autoLoad = false, atTop = true, postShown = false))
        // scrolled + on: as today, only while a tapped post holds them.
        assertFalse(pill(autoLoad = true, atTop = false, postShown = false))
        assertTrue(pill(autoLoad = true, atTop = false, postShown = true))
        // scrolled + off: as today.
        assertTrue(pill(autoLoad = false, atTop = false, postShown = false))
        // Nothing waiting, or the setting off: no pill.
        assertFalse(FeedStayPut.showsNewPostsPill(true, false, 0, isAtTop = false, postShown = false))
        assertFalse(FeedStayPut.showsNewPostsPill(false, false, 3, isAtTop = false, postShown = false))
    }

    @Test fun `a tapped post holds new posts only below the top`() {
        assertFalse(FeedStayPut.holdsForOpenPost(postShown = true, isAtTop = true))
        assertTrue(FeedStayPut.holdsForOpenPost(postShown = true, isAtTop = false))
        assertFalse(FeedStayPut.holdsForOpenPost(postShown = false, isAtTop = false))
    }

    @Test fun `below the top the row being read is held`() {
        assertFalse(FeedStayPut.keepsReading(isAtTop = true))
        assertTrue(FeedStayPut.keepsReading(isAtTop = false))
    }

    @Test fun `the held row moves down by what went in above`() {
        val before = listOf("d", "e", "f", "g")
        val after = listOf("a", "b", "c") + before
        // Reading "f" at index 2: three posts went in, so it is now at 5.
        assertEquals(5, FeedStayPut.heldIndex(after, "f", oldIndex = 2))
        assertNull("not moved", FeedStayPut.heldIndex(before, "f", oldIndex = 2))
        assertNull("left the list", FeedStayPut.heldIndex(listOf("x", "y"), "f", oldIndex = 2))
    }

    @Test fun `new above counts the rows over the reader since the top they saw`() {
        val keys = listOf("n1", "n2", "n3", "old1", "old2", "old3", "old4")
        // Saw old1 at the top, three went in, reading old3 (index 5).
        assertEquals(3, FeedStayPut.newAbove(keys, seenTop = "old1", firstVisible = 5))
        // Scrolled up to n3 (index 2): two left above.
        assertEquals(2, FeedStayPut.newAbove(keys, seenTop = "old1", firstVisible = 2))
        assertEquals(0, FeedStayPut.newAbove(keys, seenTop = "old1", firstVisible = 0))
        assertEquals("nothing new", 0, FeedStayPut.newAbove(keys, seenTop = "n1", firstVisible = 5))
        assertEquals("a reload starts over", 0, FeedStayPut.newAbove(keys, seenTop = "gone", firstVisible = 5))
        assertEquals(0, FeedStayPut.newAbove(keys, seenTop = null, firstVisible = 5))
        assertEquals("3 new above", FeedStayPut.aboveLabel(3))
    }

    @Test fun `auto-apply no longer waits for the top`() {
        val src = File("src/main/java/com/nostrvault/ui/screens/feed/FeedScreenEffects.kt").readText()
            .substringAfter("internal fun FeedAutoApplyEffect(").substringBefore("internal suspend fun LazyListState.applyHoldingReadRow")
        assertFalse(src.contains("autoLoad() && isAtTop()"))
        assertTrue(src.contains("applyHoldingReadRow"))
    }

    /** Posts going in above the reader, also right after Show fewer, moved the feed down by the cards behind the toolbar. */
    @Test
    fun `the row held is the one below the toolbar, not one drawn behind it`() {
        val drawn = listOf(8 to "behind1", 9 to "behind2", 10 to "read", 11 to "next")
        assertEquals("read", FeedStayPut.readRow(drawn, firstVisible = 10))
        assertEquals(null, FeedStayPut.readRow(emptyList(), firstVisible = 0))
    }
}
