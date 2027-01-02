package com.nostrvault.ui.screens.profile

import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * Rows stay put while the follow list page is open (user report, 3.5.4 (185), 2027-01-02): a tap changes only its
 * button, so the next tap can't land on someone else's "Following".
 */
class FollowListPlacementTest {
    private val a = "a".repeat(64)
    private val b = "b".repeat(64)
    private val c = "c".repeat(64)

    @Test fun groupsFollowTheListWhileItLoadsThenHold() {
        val p = FollowListPlacement()
        assertEquals(emptySet<String>(), p.groups(emptyList(), known = false))
        assertEquals(setOf(a), p.groups(listOf(a), known = false))
        assertEquals(setOf(a, b), p.groups(listOf(a, b), known = true))
        // A follow, an unfollow, a rollback: the groups don't move.
        assertEquals(setOf(a, b), p.groups(listOf(a, b, c), known = true))
        assertEquals(setOf(a, b), p.groups(listOf(a), known = true))
        assertEquals(setOf(a, b), p.groups(listOf(a, b), known = true))
    }

    @Test fun anUnfollowedRowStaysOnYourFollowingTab() {
        val p = FollowListPlacement()
        assertEquals(listOf(a, b, c), p.rows(listOf(a, b, c), known = true))
        assertEquals(listOf(a, b, c), p.rows(listOf(a, c), known = true))
        // Followed back: still one row, in its place.
        assertEquals(listOf(a, b, c), p.rows(listOf(a, c, b), known = true))
    }

    @Test fun someoneFollowedElsewhereGoesAtTheEnd() {
        val p = FollowListPlacement()
        p.rows(listOf(b, c), known = true)
        assertEquals(listOf(b, c, a), p.rows(listOf(a, c), known = true))
    }

    @Test fun rowsFollowTheListUntilItIsKnown() {
        val p = FollowListPlacement()
        assertEquals(listOf(a), p.rows(listOf(a), known = false))
        assertEquals(emptyList<String>(), p.rows(emptyList(), known = false))
        assertEquals(listOf(b), p.rows(listOf(b), known = true))
        assertEquals(listOf(b), p.rows(emptyList(), known = true))
    }
}
