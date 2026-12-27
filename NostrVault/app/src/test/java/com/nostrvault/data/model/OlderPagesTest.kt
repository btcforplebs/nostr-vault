package com.nostrvault.data.model

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** One slow or empty page doesn't end a feed; every relay saying "nothing older" does. */
class OlderPagesTest {
    private val pages = OlderPages()

    @Test fun aRelayThatDidNotAnswerKeepsTheFeedGoing() {
        assertFalse(pages.pageDone(added = 0, answered = 1, asked = 3))
        assertFalse(pages.reached)
    }

    @Test fun everyRelayWithNothingOlderIsTheEnd() {
        pages.pageDone(added = 0, answered = 3, asked = 3)
        assertTrue(pages.reached)
    }

    @Test fun threeQuietPagesInARowAreTheEnd() {
        repeat(2) { pages.pageDone(added = 0, answered = 1, asked = 2) }
        assertFalse(pages.reached)
        pages.pageDone(added = 4, answered = 1, asked = 2)
        repeat(2) { pages.pageDone(added = 0, answered = 1, asked = 2) }
        assertFalse("posts in between start the count again", pages.reached)
        pages.pageDone(added = 0, answered = 1, asked = 2)
        assertTrue(pages.reached)
    }

    @Test fun offlineIsNeverTheEnd() {
        repeat(5) { assertFalse(pages.pageDone(added = 0, answered = 0, asked = 2)) }
        assertFalse(pages.reached)
    }

    @Test fun aPageOfHiddenPostsGoesOnFromWhereItEnded() {
        assertEquals(1_000, pages.until(1_000))
        assertTrue(pages.pageDone(added = 0, answered = 2, asked = 2, hiddenOldest = listOf(700, 850)))
        assertFalse(pages.reached)
        assertEquals("no relay's posts are jumped over", 850, pages.until(1_000))
        assertFalse(pages.pageDone(added = 1, answered = 2, asked = 2, hiddenOldest = listOf(600)))
        assertEquals("the list has grown: from its own end again", 640, pages.until(640))
    }

    @Test fun hiddenPagesAskByThemselvesOnlyAFewTimes() {
        val again = List(4) { pages.pageDone(added = 0, answered = 1, asked = 1, hiddenOldest = listOf(900L - it)) }
        assertEquals(listOf(true, true, false, true), again)
        assertFalse(pages.reached)
    }
}
