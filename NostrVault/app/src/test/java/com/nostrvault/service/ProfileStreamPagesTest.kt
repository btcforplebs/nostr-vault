package com.nostrvault.service

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.remote.LookupSocketPool
import com.nostrvault.data.remote.RelayConnection
import com.nostrvault.data.remote.WebSocketClient.ConnectionState
import com.nostrvault.relay.HavenConfig
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Test

/** The real [NostrService.ProfileStream] on the real pool: how a profile page that got nowhere is reported. */
class ProfileStreamPagesTest {
    private val url = "wss://relay.example.com"
    private val dialled = mutableListOf<MutableStateFlow<ConnectionState>>()
    private lateinit var pool: LookupSocketPool
    private var refusesAtOnce = false
    private val said = mutableListOf<String>()

    private fun TestScope.stream(maxSockets: Int): NostrService.ProfileStream {
        pool = LookupSocketPool(backgroundScope, {
            val state = MutableStateFlow(if (refusesAtOnce) ConnectionState.DISCONNECTED else ConnectionState.CONNECTING).also { dialled += it }
            mockk<RelayConnection>(relaxed = true) {
                every { messages } returns MutableSharedFlow()
                every { connectionState } returns state
                every { lent } returns false
            }
        }, clock = { testScheduler.currentTime }, maxSockets = maxSockets)
        val config = mockk<ConfigStore>(relaxed = true) {
            every { config } returns MutableStateFlow(HavenConfig())
            every { activeAccountHexPubkey } returns MutableStateFlow("c".repeat(64))
        }
        val nostr = mockk<NostrService>(relaxed = true) {
            every { configStore } returns config
            every { scope } returns backgroundScope
            every { lookupPool } returns pool
        }
        return nostr.ProfileStream("b".repeat(64), listOf(url)).apply {
            onRelayFailed = { _, sent -> said += "opening sent=$sent" }
            onOlderMissed = { _, _ -> said += "missed" }
            onOlderUnsent = { _, _ -> said += "unsent" }
        }
    }

    @Test fun eachPageDialsOnceThoughTheRelayJustDropped() = runTest {
        val s = stream(maxSockets = 32)
        // Opened while its relay is cooling down from someone else's lookup: that page dials too.
        val other = launch { pool.query(url, "other", listOf("{}"), 1_000) {} }
        runCurrent(); dialled.single().value = ConnectionState.DISCONNECTED; runCurrent(); other.cancel(); dialled.clear()
        s.start(); runCurrent()
        assertEquals(1, dialled.size)
        for (n in 1..3) {
            dialled.last().value = ConnectionState.DISCONNECTED; runCurrent()
            assertEquals(n, dialled.size)
            s.loadOlder { 5L }; runCurrent()
            assertEquals("page $n", n + 1, dialled.size)
        }
        assertEquals(listOf("opening sent=true", "missed", "missed"), said)
    }

    @Test fun aPageThatNeverWentOutIsNotAMiss() = runTest {
        val s = stream(maxSockets = 0)
        s.start(); runCurrent()
        s.loadOlder { 5L }; s.loadOlderTagged { 5L }; runCurrent()
        assertEquals(0, dialled.size)
        assertEquals(listOf("opening sent=false", "unsent", "unsent"), said)
    }

    /** Blocked, held after a 429 or as unreachable, a bad address: it failed, so the list can go on without it. */
    @Test fun aRelayRefusedOnTheSpotIsAMiss() = runTest {
        refusesAtOnce = true
        val s = stream(maxSockets = 32)
        s.start(); runCurrent()
        s.loadOlder { 5L }; s.loadOlderTagged { 5L }; runCurrent()
        assertEquals(listOf("opening sent=true", "missed", "missed"), said)
    }
}
