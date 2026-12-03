package com.nostrvault.vaultguide

import org.junit.Assert.assertEquals
import org.junit.Test

/** First-run report break 6: the ready card printed the 500 cap as a count. */
class ReachTextTest {
    @Test
    fun underTheCapIsTheCount() {
        assertEquals("499", FillYourFeedGuide.reachText(499))
        assertEquals("12", FillYourFeedGuide.reachText(12))
    }

    @Test
    fun atOrPastTheCapReadsPlus() {
        assertEquals("500+", FillYourFeedGuide.reachText(500))
        assertEquals("500+", FillYourFeedGuide.reachText(1_200))
    }
}
