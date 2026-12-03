package com.nostrvault.service

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** A follow from the guide always counts: never rolled back, retried quietly. */
class KeptFollowTest {
    @Test
    fun backoffDoublesFromTwoSecondsToAMinute() {
        assertEquals(listOf(2_000L, 4_000L, 8_000L, 16_000L, 32_000L, 60_000L, 60_000L),
            (1..7).map(KeptFollow::delayMs))
    }

    @Test
    fun aboutEightMinutesOfTries() {
        val total = (1..KeptFollow.MAX_ATTEMPTS).sumOf(KeptFollow::delayMs)
        assertTrue(total in 6 * 60_000L..10 * 60_000L)
    }

    @Test
    fun anotherEditCarriesTheKeptFollow() {
        // Follow 1 is still retrying when follow 2 publishes: 2's list must still name 1.
        val pending = mapOf("one" to "me", "other" to "someone-else")
        assertEquals(listOf("two", "one"), KeptFollow.withPending(listOf("two"), pending, owner = "me"))
    }

    @Test
    fun alreadyOnTheListIsNotAddedTwice() {
        assertEquals(listOf("one"), KeptFollow.withPending(listOf("one"), mapOf("one" to "me"), "me"))
    }

    @Test
    fun aRelayTakingTheListEndsTheRetries() {
        val pending = mutableMapOf("one" to "me", "two" to "me", "x" to "other")
        KeptFollow.published(pending, listOf("one", "x"), owner = "me")
        assertEquals(mapOf("two" to "me", "x" to "other"), pending)
    }

    @Test
    fun retriesStopOnUnfollowOrAccountSwitch() {
        assertTrue(KeptFollow.stillWanted("one", mapOf("one" to "me"), "me", activeNow = "me"))
        assertFalse(KeptFollow.stillWanted("one", emptyMap(), "me", activeNow = "me"))
        assertFalse(KeptFollow.stillWanted("one", mapOf("one" to "me"), "me", activeNow = "you"))
    }
}
