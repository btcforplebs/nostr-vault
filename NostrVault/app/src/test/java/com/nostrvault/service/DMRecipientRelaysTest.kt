package com.nostrvault.service

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.relay.HavenConfig
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Test

/** Which relays a message goes to, by whose list they come from ([fetchRecipientDMRelays]). */
class DMRecipientRelaysTest {
    private val me = "a".repeat(64)
    private val second = "b".repeat(64)
    private val them = "c".repeat(64)
    private val home = "wss://192.168.1.20"

    private fun service(dm: Map<String, List<String>>, inbox: Map<String, List<String>>): DMService {
        val config = mockk<HavenConfig>(relaxed = true)
        every { config.allAccountNpubs() } returns listOf("npub-me", "npub-second")
        every { config.activeBlastrRelays } returns listOf(home, "wss://write.example")
        val store = mockk<ConfigStore>(relaxed = true)
        every { store.config } returns MutableStateFlow(config)
        val nostr = mockk<NostrService>(relaxed = true)
        every { nostr.configStore } returns store
        every { nostr.npubToHex("npub-me") } returns me
        every { nostr.npubToHex("npub-second") } returns second
        // Both lists are known, so nothing is looked up.
        every { nostr._dmRelayLists } returns MutableStateFlow(dm)
        every { nostr.dmRelayLists } returns MutableStateFlow(dm)
        every { nostr._relayLists } returns MutableStateFlow(inbox)
        every { nostr.relayLists } returns MutableStateFlow(inbox)
        val service = mockk<DMService>(relaxed = true)
        every { service.nostrService } returns nostr
        every { service.configStore } returns store
        return service
    }

    @Test
    fun `someone else's home relays are left out`() = runTest {
        val s = service(mapOf(them to listOf(home, "wss://dm.example")), mapOf(them to emptyList()))
        assertEquals(listOf("wss://dm.example"), s.fetchRecipientDMRelays(them))
        assertEquals(listOf("wss://dm.example"), s.fetchRecipientDMRelays(them, nip17 = false))
    }

    @Test
    fun `someone else with only home relays can't be reached`() = runTest {
        val s = service(mapOf(them to listOf(home)), mapOf(them to listOf(home, "wss://inbox.example")))
        assertEquals(emptyList<String>(), s.fetchRecipientDMRelays(them))
        assertEquals(listOf("wss://inbox.example"), s.fetchRecipientDMRelays(them, nip17 = false))
    }

    @Test
    fun `your own accounts keep their home relays`() = runTest {
        val s = service(
            mapOf(me to listOf(home, "wss://dm.example"), second to emptyList()),
            mapOf(me to emptyList(), second to listOf(home)),
        )
        assertEquals(listOf(home, "wss://dm.example"), s.fetchRecipientDMRelays(me))
        assertEquals(listOf(home), s.fetchRecipientDMRelays(second))
    }
}
