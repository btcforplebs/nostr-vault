package com.nostrvault.service

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class RelayListChecksTest {
    private val now = 1_800_000_000L

    @Test
    fun neverAskedIsStaleAndAskedTodayIsNot() {
        val checks = RelayListChecks()
        assertTrue(checks.isStale("a", now))
        checks.stamp(listOf("a"), now)
        assertFalse(checks.isStale("a", now + RelayListChecks.MAX_AGE_SECONDS - 1))
        assertTrue(checks.isStale("a", now + RelayListChecks.MAX_AGE_SECONDS))
    }

    @Test
    fun diskStampsMergeNewestAndOldOnesAreNotSaved() {
        val checks = RelayListChecks()
        checks.stamp(listOf("a"), now)
        checks.load(mapOf("a" to now - 100, "b" to now - 200, "c" to now - RelayListChecks.KEEP_SECONDS))
        assertEquals(mapOf("a" to now, "b" to now - 200), checks.snapshot(now))
    }
}
