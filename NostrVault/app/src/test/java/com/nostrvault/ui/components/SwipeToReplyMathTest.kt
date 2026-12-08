package com.nostrvault.ui.components

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The swipe-left-to-reply numbers: left only, capped, and the line where letting go replies. */
class SwipeToReplyMathTest {
    private val max = 96f
    private val line = 64f

    @Test fun followsLeftOnlyAndStopsAtMax() {
        assertEquals(-30f, SwipeToReplyMath.follow(0f, -30f, max))
        assertEquals(0f, SwipeToReplyMath.follow(0f, 40f, max))
        assertEquals(-max, SwipeToReplyMath.follow(-90f, -50f, max))
        assertEquals(-10f, SwipeToReplyMath.follow(-50f, 40f, max))
    }

    @Test fun repliesOnlyPastTheLine() {
        assertFalse(SwipeToReplyMath.past(-63f, line))
        assertTrue(SwipeToReplyMath.past(-64f, line))
        assertFalse(SwipeToReplyMath.past(0f, line))
    }

    @Test fun arrowFadesInUpToTheLine() {
        assertEquals(0f, SwipeToReplyMath.progress(0f, line))
        assertEquals(0.5f, SwipeToReplyMath.progress(-32f, line))
        assertEquals(1f, SwipeToReplyMath.progress(-90f, line))
    }
}
