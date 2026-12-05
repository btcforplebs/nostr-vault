package com.nostrvault.ui.screens.feed

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** NU5: under "Unfiltered: people you don't know yet" the empty text named follows and network. */
class HashtagFeedEmptyTextTest {
    @Test
    fun unfilteredNeverNamesFollowsOrNetwork() {
        val text = HashtagFeedEmptyText.empty(selected = null, everyone = false, screened = true)
        assertEquals("No posts in your hashtags yet", text)
        assertFalse(text.contains("follow"))
        assertFalse(HashtagFeedEmptyText.pointsAtShield(everyone = false, screened = true))
    }

    @Test
    fun underTheWebOfTrustItNamesTheScopeAndTheShield() {
        assertEquals(
            "No posts in your hashtags from people you follow or your network yet",
            HashtagFeedEmptyText.empty(selected = null, everyone = false, screened = false),
        )
        assertTrue(HashtagFeedEmptyText.pointsAtShield(everyone = false, screened = false))
    }

    @Test
    fun everyoneAndOneTag() {
        assertEquals("No posts in your hashtags yet", HashtagFeedEmptyText.empty(null, everyone = true, screened = false))
        assertEquals("No posts tagged #art yet", HashtagFeedEmptyText.empty("art", everyone = false, screened = true))
        assertFalse(HashtagFeedEmptyText.pointsAtShield(everyone = true, screened = false))
    }
}
