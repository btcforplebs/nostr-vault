package com.nostrvault.service

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.relay.HavenConfig
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.flow.MutableStateFlow
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * hzrd149's relay list has wss://relay.damus.io and wss://relay.damus.io/.
 * take(3) before de-duplicating asked damus twice and never pyramid.
 */
class OutboxRelayPickTest {
    private val hzrd = "f".repeat(64)
    private val outbox = listOf("wss://relay.damus.io", "wss://relay.damus.io/", "wss://pyramid.fiatjaf.com", "wss://nostrue.com")

    @Test fun sameRelayWrittenTwoWaysCountsOnce() {
        assertEquals(listOf("wss://relay.damus.io", "wss://pyramid.fiatjaf.com", "wss://nostrue.com"), outbox.firstDistinctRelays())
    }

    @Test fun profilePageAsksThreeRealOutboxRelays() {
        val config = mockk<HavenConfig> {
            every { nostrURL } returns "ws://127.0.0.1:3355"
            every { readRelays } returns listOf("wss://relay.primal.net/", "WSS://relay.damus.io")
        }
        val store = mockk<ConfigStore> { every { this@mockk.config } returns MutableStateFlow(config) }
        val nostr = mockk<NostrService>(relaxed = true)
        every { nostr.configStore } returns store
        every { nostr._outboxRelays } returns MutableStateFlow(mapOf(hzrd to outbox))

        val urls = nostr.profileRelayUrls(hzrd)

        assertTrue("pyramid asked: $urls", "wss://pyramid.fiatjaf.com" in urls)
        assertTrue("nostrue asked: $urls", "wss://nostrue.com" in urls)
        assertEquals("no relay twice: $urls", urls.size, urls.map { it.trimEnd('/').lowercase() }.distinct().size)
    }
}
