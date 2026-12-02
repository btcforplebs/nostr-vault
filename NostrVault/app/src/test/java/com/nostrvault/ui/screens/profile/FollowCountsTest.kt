package com.nostrvault.ui.screens.profile

import com.nostrvault.data.model.VertexReputation.Reply
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The profile header's two numbers: Vertex first, the same rules as Apple and web (2026-12-02). */
class FollowCountsTest {

    @Test fun `Vertex gives both numbers, with no plus`() {
        val c = FollowCounts.of(Reply.Followers(1_480, follows = 768), contacts = 700, counted = 900)
        assertEquals(768, c.following)
        assertEquals(1_480, c.followers)
        assertFalse(c.followersPlus)
        assertEquals("768", followingText(c))
        assertEquals("1.5k", followersText(c))
    }

    @Test fun `Vertex without follows keeps the contact list`() {
        val c = FollowCounts.of(Reply.Followers(50), contacts = 12, counted = null)
        assertEquals(12, c.following)
        assertEquals("50", followersText(c))
    }

    @Test fun `without Vertex, relay counts read with a plus`() {
        val c = FollowCounts.of(null, contacts = 1_000, counted = 494)
        assertEquals("1.0k", followingText(c))
        assertEquals("494+", followersText(c))
        assertTrue(c.followersPlus)
    }

    @Test fun `unknown reads a dash`() {
        val c = FollowCounts.of(null, contacts = null, counted = 0)
        assertNull(c.followers)
        assertEquals("—", followingText(c))
        assertEquals("—", followersText(c))
        assertEquals("—", followersText(FollowCounts()))
    }

    @Test fun `showing line only when the list holds fewer rows than the tab`() {
        assertEquals("Showing 100 of 1.3k", FollowListLogic.showingLine(100, 1_300, "1.3k"))
        assertEquals("Showing 494 of 494+", FollowListLogic.showingLine(494, 495, "494+"))
        assertNull(FollowListLogic.showingLine(1_300, 1_300, "1.3k"))
        assertNull(FollowListLogic.showingLine(10, null, "10"))
    }
}
