package com.nostrvault.service

import com.nostrvault.data.model.BackgroundAccumulator
import com.nostrvault.data.model.FeedNote
import org.junit.Assert.assertEquals
import org.junit.Test

/** iOS #4043 and #4015 on Android: where a feed's REQ starts, and a late note of the previous list. */
class FeedComputedStartTest {
    private val now = 1_800_000_000L

    @Test fun `a feed's own list starts at its oldest note, a computed one a week back`() {
        assertEquals(now - 3_600, FeedResumeSince.start(now - 3_600, computed = false, nowSec = now))
        assertEquals(now - FeedResumeSince.WEEK_SEC, FeedResumeSince.start(now - 3_600, computed = true, nowSec = now))
        assertEquals(now - FeedResumeSince.WEEK_SEC, FeedResumeSince.start(null, computed = false, nowSec = now))
    }

    @Test fun `a note parsed for the previous list is not added after a reset`() {
        var epoch = 0
        val mine = epoch
        val note = FeedNote.fromEvent("a".repeat(64), "b".repeat(64), "hi", emptyList(), now, 1)
        val accumulator = BackgroundAccumulator()
        accumulator.addNote(note) { mine == epoch }
        assertEquals(1, accumulator.drain().notes.size)
        epoch++
        accumulator.addNote(note) { mine == epoch }
        assertEquals(0, accumulator.drain().notes.size)
    }
}
