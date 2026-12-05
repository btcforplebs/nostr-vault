package com.nostrvault.service

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.LiveStream
import com.nostrvault.relay.HavenConfig
import com.nostrvault.relay.RelayBlocklist
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.util.concurrent.CopyOnWriteArrayList

/**
 * P9-5: the live chat reads from the stream's own relays and the 2 fallbacks only, not every feed relay; a sent line
 * still reaches the feed relays, as before.
 */
class LiveChatReadCapTest {
    private val named = listOf("wss://chat-one.invalid", "wss://chat-two.invalid")
    private val feed = (1..5).map { "wss://feed-$it.invalid" }
    private val stream = LiveStream(
        hostPubkey = "a".repeat(64), identifier = "live", createdAt = 1, title = null, summary = null, imageUrl = null,
        streamingUrl = null, status = "live", participants = null, chatRelays = named,
    )
    private val published = CopyOnWriteArrayList<String>()
    private val realBlocklist = RelayBlocklist.source
    private lateinit var service: LiveChatService

    @Before
    fun setUp() {
        // No real dials from a unit test: the fallbacks (primal, zap.stream) are refused like Never connect.
        RelayBlocklist.source = { LiveChatService.STREAMING_RELAYS }
        val config: ConfigStore = mockk(relaxed = true)
        every { config.config } returns MutableStateFlow(HavenConfig(feedRelays = feed))
        val nostr: NostrService = mockk(relaxed = true)
        coEvery { nostr.signEventAsync(any(), any(), any(), any(), any(), any(), any(), any()) } returns
            NostrEvent(id = "e".repeat(64), pubkey = "b".repeat(64), createdAt = 2, kind = LiveChatService.CHAT_KIND, tags = emptyList(), content = "hi", sig = "")
        coEvery { nostr.publishAwaitingOk(any(), any(), any()) } answers { published.add(secondArg()); true to "" }
        service = LiveChatService(config, nostr)
    }

    @After
    fun tearDown() {
        service.leave()
        RelayBlocklist.source = realBlocklist
    }

    private fun waitFor(what: String, check: () -> Boolean) {
        val end = System.currentTimeMillis() + 5_000
        while (!check()) {
            if (System.currentTimeMillis() > end) throw AssertionError("timed out waiting for $what")
            Thread.sleep(20)
        }
    }

    @Test
    fun `a stream naming 2 relays with 5 feed relays opens 4 read sockets, not 9`() {
        service.join(stream)
        waitFor("read sockets") { service.readSocketCount >= 4 }
        Thread.sleep(200)
        assertEquals(4, service.readSocketCount)
        assertEquals(named + LiveChatService.STREAMING_RELAYS, LiveChatService.readRelays(named))
    }

    @Test
    fun `a sent line still goes to every feed relay`() = runBlocking {
        service.join(stream)
        waitFor("read sockets") { service.readSocketCount >= 4 }
        // No read socket is open here, so the send stands on the feed relays' OKs.
        assertTrue(service.send(stream, "hi"))
        assertEquals(feed.toSet(), published.toSet())
    }

    @Test
    fun `feed relays the chat already reads are not sent to twice`() {
        assertEquals(listOf("wss://feed-1.invalid"), LiveChatService.sendOnlyRelays(named, listOf(named[0], "wss://feed-1.invalid", LiveChatService.STREAMING_RELAYS[0])))
    }
}
