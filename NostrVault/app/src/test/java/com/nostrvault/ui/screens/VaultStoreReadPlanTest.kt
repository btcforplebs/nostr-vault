package com.nostrvault.ui.screens

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** LogePhone freeze 12-05 (Apple #3162 twin): whole store reads at most once a minute, since-reads between. */
class VaultStoreReadPlanTest {
    private val key = VaultStoreReadPlan.key("A".repeat(64), 1)
    private val t0 = 1_800_000_000_000L

    @Test
    fun `nothing held or never answered - whole`() {
        val plan = VaultStoreReadPlan()
        assertEquals(VaultStoreReadPlan.Read.Whole, plan.read(key, t0, newestHeld = 1_800_000_000))
        plan.wholeAnswered(key, t0)
        assertEquals(VaultStoreReadPlan.Read.Whole, plan.read(key, t0 + 1_000, newestHeld = null))
    }

    @Test
    fun `within the floor - since the newest held less slack`() {
        val plan = VaultStoreReadPlan()
        plan.wholeAnswered(key, t0)
        val read = plan.read(key, t0 + 5_000, newestHeld = 1_799_999_000)
        assertEquals(VaultStoreReadPlan.Read.Since(1_799_999_000 - VaultStoreReadPlan.SLACK_SECONDS), read)
    }

    @Test
    fun `a future-dated newest counts from now`() {
        val plan = VaultStoreReadPlan()
        plan.wholeAnswered(key, t0)
        val read = plan.read(key, t0 + 5_000, newestHeld = 1_900_000_000) as VaultStoreReadPlan.Read.Since
        assertEquals(t0 / 1000 + 5 - VaultStoreReadPlan.SLACK_SECONDS, read.since)
    }

    @Test
    fun `past the floor, another account or generation, or forgotten - whole again`() {
        val plan = VaultStoreReadPlan()
        plan.wholeAnswered(key, t0)
        assertEquals(VaultStoreReadPlan.Read.Whole, plan.read(key, t0 + VaultStoreReadPlan.WHOLE_FLOOR_MS, 1_800_000_000))
        assertEquals(VaultStoreReadPlan.Read.Whole, plan.read(VaultStoreReadPlan.key("a".repeat(64), 2), t0 + 1, 1_800_000_000))
        assertEquals(VaultStoreReadPlan.Read.Whole, plan.read(key, t0 - 1, 1_800_000_000))
        plan.forget()
        assertEquals(VaultStoreReadPlan.Read.Whole, plan.read(key, t0 + 1, 1_800_000_000))
    }

    @Test
    fun `the next whole read is due at the floor`() {
        val plan = VaultStoreReadPlan()
        assertEquals(0L, plan.wholeDueInMs(key, t0))
        plan.wholeAnswered(key, t0)
        assertEquals(50_000L, plan.wholeDueInMs(key, t0 + 10_000))
        assertEquals(0L, plan.wholeDueInMs(key, t0 + 70_000))
    }

    @Test
    fun `a since-read narrows only the store filters`() {
        val f = VaultActivityViewModel.refreshFilters("a".repeat(64), since = 1_000L, storeSince = 400L)
        assertTrue(f.store.all { "\"since\":400" in it })
        assertTrue(f.socket.all { "\"since\":1000" in it })
    }
}
