package com.nostrvault.service

import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.remote.LookupSocketPool
import io.mockk.coEvery
import io.mockk.coVerify
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Opening a profile asks the profile relays for its kind 0 at once. Before,
 * it went through the metadata pool's 2 s batch, so a header whose kind 0
 * only the indexes hold appeared after 2.4-2.9 s.
 */
class OpenedProfileFetchTest {
    private val pk = "c".repeat(64)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)

    @After fun tearDown() { scope.cancel() }

    private fun service(profiles: Map<String, FeedProfile>): Pair<NostrService, LookupSocketPool> {
        val pool = mockk<LookupSocketPool>()
        coEvery { pool.query(any(), any(), any(), any(), any(), any(), any()) } returns LookupSocketPool.Outcome.EOSE
        val nostr = mockk<NostrService>(relaxed = true)
        every { nostr.lookupPool } returns pool
        every { nostr.scope } returns scope
        every { nostr._profiles } returns MutableStateFlow(profiles)
        return nostr to pool
    }

    @Test fun strangersKindZeroIsAskedOfEveryProfileRelayWithoutTheBatchWait() {
        val (nostr, pool) = service(emptyMap())
        nostr.fetchOpenedProfile(pk)
        val filter = """{"kinds":[0],"authors":["$pk"],"limit":1}"""
        for (relay in NostrService.PROFILE_RELAYS) {
            // Well inside PROFILE_FLUSH_DELAY_MS: no batch timer in the way.
            coVerify(timeout = 500) { pool.query(relay, match { it.startsWith("opened-") }, listOf(filter), any(), any(), any(), any()) }
        }
    }

    @Test fun freshCachedProfileIsNotAskedAgain() {
        val now = System.currentTimeMillis()
        val (nostr, pool) = service(mapOf(pk to FeedProfile(pubkey = pk, name = "x", fetchedAt = now)))
        nostr.fetchOpenedProfile(pk)
        coVerify(exactly = 0) { pool.query(any(), any(), any(), any(), any(), any(), any()) }
    }

    @Test fun needsFetchRules() {
        val now = 10L * NostrService.PROFILE_TTL_MS
        assertTrue(openedProfileNeedsFetch(null, now))
        assertFalse(openedProfileNeedsFetch(FeedProfile(pubkey = pk), now))
        assertFalse(openedProfileNeedsFetch(FeedProfile(pubkey = pk, fetchedAt = now - 1), now))
        assertTrue(openedProfileNeedsFetch(FeedProfile(pubkey = pk, fetchedAt = now - NostrService.PROFILE_TTL_MS), now))
        assertEquals("wss://primus.nostr1.com", openedProfileRelays().first())
    }
}
