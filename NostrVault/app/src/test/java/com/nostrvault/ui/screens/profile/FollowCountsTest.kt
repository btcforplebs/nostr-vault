package com.nostrvault.ui.screens.profile

import com.nostrvault.data.model.VertexReputation.Reply
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The profile header's two numbers (Logen 2026-12-02, 8bc5402e): Following
 * and one follower number, "N in web of trust" or, with Vertex on, "M in network".
 */
class FollowCountsTest {

    @Test fun `Vertex on gives both numbers in network, with no plus`() {
        val c = FollowCounts.of(true, Reply.Followers(1_480, follows = 768), contacts = 700, counted = 900, inWeb = 300, exact = true)
        assertEquals("768", followingText(c))
        assertEquals("1.5k", followersText(c))
        assertEquals("in network", followersWords(c))
        assertFalse(c.followersPlus)
    }

    @Test fun `Vertex without follows keeps the contact list`() {
        val c = FollowCounts.of(true, Reply.Followers(50), contacts = 12, counted = null, inWeb = null, exact = false)
        assertEquals(12, c.following)
        assertEquals("50", followersText(c))
    }

    @Test fun `Vertex on but silent, relay counts read with a plus`() {
        val c = FollowCounts.of(true, null, contacts = 1_000, counted = 494, inWeb = 20, exact = false)
        assertEquals("494+", followersText(c))
        assertEquals("in network", followersWords(c))
        assertTrue(c.followersPlus)
    }

    @Test fun `Vertex off shows followers in your web, never the relay count`() {
        val c = FollowCounts.of(false, null, contacts = 1_000, counted = 1_500, inWeb = 48, exact = false)
        assertEquals("1.0k", followingText(c))
        assertEquals("48+", followersText(c))
        assertEquals("in web of trust", followersWords(c))
    }

    @Test fun `own ledger in web is exact`() {
        val c = FollowCounts.of(false, null, contacts = 10, counted = 900, inWeb = 494, exact = true)
        assertEquals("494", followersText(c))
    }

    @Test fun `unknown reads a dash`() {
        assertEquals("—", followersText(FollowCounts.of(false, null, null, null, inWeb = null, exact = false)))
        assertEquals("0", followersText(FollowCounts.of(false, null, null, null, inWeb = 0, exact = false)))
        val c = FollowCounts.of(true, null, contacts = null, counted = 0, inWeb = null, exact = false)
        assertNull(c.followers)
        assertEquals("—", followingText(c))
        assertEquals("—", followersText(FollowCounts()))
    }

    @Test fun `list tab words match the header`() {
        assertEquals("In network", FollowListLogic.followersWord(true))
        assertEquals("In web of trust", FollowListLogic.followersWord(false))
        assertTrue(FollowListLogic.VERTEX_HINT.contains("Settings › Appearance"))
    }

    @Test fun `showing line only when the list holds fewer rows than the tab`() {
        assertEquals("Showing 100 of 1.3k", FollowListLogic.showingLine(100, 1_300, "1.3k"))
        assertNull(FollowListLogic.showingLine(1_300, 1_300, "1.3k"))
        assertNull(FollowListLogic.showingLine(10, null, "10"))
    }
}
