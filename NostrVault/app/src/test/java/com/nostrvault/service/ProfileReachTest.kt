package com.nostrvault.service

import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Before
import org.junit.Test

/**
 * A profile save counts every relay that took it, the indexers too, and says
 * so once the author's relays accepted it (Logen go 7be696c3, 2026-12-16).
 */
@OptIn(ExperimentalCoroutinesApi::class)
class ProfileReachTest {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
    private val event = NostrEvent("e".repeat(64), "a".repeat(64), 1_797_400_000, 0, emptyList(), "{}", "s".repeat(128))

    @Before fun setUp() { Dispatchers.setMain(Dispatchers.Unconfined) }
    @After fun tearDown() { scope.cancel(); Dispatchers.resetMain() }

    private fun waitFor(ok: () -> Boolean) {
        val until = System.currentTimeMillis() + 5_000
        while (!ok() && System.currentTimeMillis() < until) Thread.sleep(10)
    }

    private fun nostr(answers: Map<String, Pair<Boolean, String>>): NostrService {
        val nostr = mockk<NostrService>(relaxed = true)
        every { nostr.scope } returns scope
        for ((url, answer) in answers) coEvery { nostr.publishAwaitingOk(event, url, any()) } returns answer
        return nostr
    }

    @Test
    fun countsEveryRelayThatTookItIncludingIndexers() {
        val nostr = nostr(mapOf(
            "wss://own.example" to (true to ""),
            "wss://blastr.example" to (false to "blocked: no"),
            "wss://purplepag.es" to (false to "duplicate: have it"),
            "wss://relay.primal.net" to (true to ""),
        ))
        val outcomes = mutableListOf<BroadcastTally.Outcome>()
        var reach: List<String>? = null
        nostr.sendTracked(
            event,
            PublishTargets.Plan(confirmed = listOf("wss://own.example"), alsoSend = listOf("wss://blastr.example")),
            ProfileIndexers.RELAYS,
            onBroadcastOutcome = { outcomes += it },
            onReach = { reach = it },
        )
        waitFor { reach != null }
        assertEquals(listOf(BroadcastTally.Outcome.ACCEPTED), outcomes)
        assertEquals(setOf("wss://own.example", "wss://purplepag.es", "wss://relay.primal.net"), reach?.toSet())
        assertEquals("Saved to 3 relays, including purplepag.es and Primal", ProfileIndexers.reach(reach!!).message)
    }

    @Test
    fun noCountWhenTheAuthorsRelaysRefusedIt() {
        val nostr = nostr(mapOf(
            "wss://own.example" to (false to "blocked: no"),
            "wss://purplepag.es" to (true to ""),
            "wss://relay.primal.net" to (true to ""),
        ))
        val outcomes = mutableListOf<BroadcastTally.Outcome>()
        var reach: List<String>? = null
        nostr.sendTracked(
            event,
            PublishTargets.Plan(confirmed = listOf("wss://own.example"), alsoSend = emptyList()),
            ProfileIndexers.RELAYS,
            onBroadcastOutcome = { outcomes += it },
            onReach = { reach = it },
        )
        // The first pass is over in well under a second; the retries wait 3 s before going again.
        Thread.sleep(1_000)
        assertNull(reach)
        assertEquals(emptyList<BroadcastTally.Outcome>(), outcomes)
    }
}
