package com.nostrvault.service

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.relay.HavenConfig
import com.nostrvault.ui.screens.settings.MediaServersDraft
import io.mockk.coEvery
import io.mockk.coVerify
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Removing the last media server publishes an empty list; nothing else ever does. */
class ServerListClearTest {
    private val owner = "11".repeat(32)
    private val own = listOf("wss://own.example")
    private val one = "https://one.example"
    private val vault = "npub1" + "q".repeat(58)
    private val config = MutableStateFlow(HavenConfig(blossomMirrors = emptyList()))
    private var signed: List<List<String>>? = null

    private fun event(vararg servers: String) =
        NostrEvent("e".repeat(64), owner, 100, 10063, servers.map { listOf("server", it) }, "", "")

    /** Runs the publish; returns why it was refused, or null once it was posted. */
    private fun publish(published: NostrEvent?, settled: Boolean = true, removed: List<String> = emptyList(), clearing: Boolean): String? {
        val nostr = mockk<NostrService>(relaxed = true)
        val store = mockk<ConfigStore>(relaxed = true) {
            every { config } returns this@ServerListClearTest.config
            every { update(any()) } answers {
                this@ServerListClearTest.config.value = firstArg<(HavenConfig) -> HavenConfig>()(this@ServerListClearTest.config.value)
            }
        }
        every { nostr.configStore } returns store
        every { nostr.scope } returns CoroutineScope(Dispatchers.IO)
        every { nostr.ownerHexPubkey } returns owner
        every { nostr._outboxRelays } returns MutableStateFlow(emptyMap())
        coEvery { nostr.ownListRelays(any()) } returns own
        coEvery { nostr.lookupNewestReplaceable(10063, owner, any(), any(), any()) } returns
            if (settled) NostrService.ReplaceableLookup(published, asked = 2, answered = 2, answeredBy = own.toSet() + "wss://purplepag.es",
                from = if (published == null) emptySet() else own.toSet())
            else NostrService.ReplaceableLookup(null, asked = 2, answered = 0)
        coEvery { nostr.signEventAsync(10063, any(), any(), any(), any(), any(), any(), any()) } answers {
            signed = arg(2)
            NostrEvent("1".repeat(64), owner, 200, 10063, arg(2), "", "")
        }
        // The list also goes to an index relay in the background: nothing leaves the test.
        coEvery { nostr.publishAwaitingOk(any(), any(), any()) } returns (true to "")
        val done = CompletableDeferred<String?>()
        nostr.publishServerListImpl(onRefused = { done.complete(it) }, onPosted = { done.complete(null) }, removed = removed, clearing = clearing)
        val why = runBlocking { withTimeout(5_000) { done.await() } }
        coVerify(exactly = if (why == null) 1 else 0) { nostr.postEvent(any(), any()) }
        return why
    }

    @Test fun `removing the last server publishes an empty list`() {
        assertNull(publish(event(one), removed = listOf(one), clearing = true))
        assertEquals(emptyList<List<String>>(), signed)
    }

    @Test fun `a list that failed to load publishes nothing`() {
        val why = publish(null, settled = false, removed = listOf(one), clearing = true)
        assertTrue(why, why != null)
        assertNull(signed)
    }

    @Test fun `with no server here and none removed the public list stays`() {
        assertEquals(ServerListRelays.NOTHING_TO_LIST, publish(event(one), clearing = false))
        assertNull(signed)
    }

    @Test fun `no published list means nothing to clear`() {
        assertEquals(ServerListRelays.NOTHING_TO_CLEAR, publish(null, removed = listOf(one), clearing = true))
        assertNull(signed)
    }

    @Test fun `a server another app added is kept`() {
        val theirs = "https://theirs.example"
        assertNull(publish(event(one, theirs), removed = listOf(one), clearing = true))
        assertEquals(listOf(listOf("server", theirs)), signed)
    }

    @Test fun `a vault can't stand alone on the list, and waits for the next public server`() {
        val next = ServerListTags.next(listOf(listOf("server", "fipsmesh://$vault/"), listOf("alt", "x")), listOf(listOf("server", one)), emptyList(), emptyList(), clearing = true)!!
        assertEquals(listOf(listOf("alt", "x")), next.tags)
        assertEquals(listOf(vault), next.waitingMesh)
        assertNull(ServerListTags.next(listOf(listOf("server", "fipsmesh://$vault/")), listOf(listOf("server", one)), emptyList(), emptyList(), clearing = false))
    }

    @Test fun `only taking the last typed server off counts as removing the last`() {
        assertTrue(MediaServersDraft(listOf(one)).removeMirror(one).removesLast)
        assertEquals(listOf(one), MediaServersDraft(listOf(one)).removeMirror(one).removed)
        assertFalse(MediaServersDraft(listOf(one, "https://two.example")).removeMirror(one).removesLast)
        assertFalse("already empty", MediaServersDraft(emptyList()).setVault(vault, true, listedNow = false).removesLast)
        assertFalse("untouched", MediaServersDraft(listOf(one)).removesLast)
    }
}
