package com.nostrvault.ui.screens

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.LiveStream
import com.nostrvault.relay.HavenConfig
import com.nostrvault.service.FeedService
import com.nostrvault.service.LiveChatService
import com.nostrvault.service.NostrService
import com.nostrvault.service.threadTrustGateSet
import com.nostrvault.service.threadTrustSet
import com.nostrvault.ui.screens.live.LiveStreamViewModel
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkStatic
import io.mockk.unmockkStatic
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Before
import org.junit.Test

/** Words that weren't signed or that no relay took come back to the person who typed them. */
@OptIn(ExperimentalCoroutinesApi::class)
class WordsNotSentTest {
    private val config = mockk<ConfigStore>(relaxed = true) {
        every { config } returns MutableStateFlow(HavenConfig())
        every { activeAccountHexPubkey } returns MutableStateFlow("f".repeat(64))
    }
    private val nostr = mockk<NostrService>(relaxed = true) {
        every { activeHexPubkey } returns "f".repeat(64)
        every { profiles } returns MutableStateFlow(emptyMap())
    }
    private val feed = mockk<FeedService>(relaxed = true) {
        every { followedPubkeys } returns MutableStateFlow(emptyList())
    }

    @Before fun setUp() {
        Dispatchers.setMain(UnconfinedTestDispatcher())
        mockkStatic("com.nostrvault.service.FeedServiceThreadTrustKt")
        every { feed.threadTrustGateSet } returns MutableStateFlow(emptySet())
        every { feed.threadTrustSet() } returns emptySet()
    }

    @After fun tearDown() {
        unmockkStatic("com.nostrvault.service.FeedServiceThreadTrustKt")
        Dispatchers.resetMain()
    }

    private fun stream(id: String) = LiveStream(
        hostPubkey = "a".repeat(64), identifier = id, createdAt = 1, title = null, summary = null, imageUrl = null,
        streamingUrl = null, status = "live", participants = null, chatRelays = listOf("wss://chat.invalid"),
    )

    @Test fun `a live chat line that didn't go out comes back to its stream`() {
        val chat = mockk<LiveChatService>(relaxed = true)
        val vm = LiveStreamViewModel(chat, mockk(relaxed = true), nostr, feed, mockk(relaxed = true), mockk(relaxed = true), config, mockk(relaxed = true))
        coEvery { chat.send(any(), any()) } returns LiveChatService.NOT_SIGNED
        vm.send(stream("one"), "hello there")
        assertEquals(LiveChatService.NOT_SIGNED, vm.status.value)
        assertNull("another stream's box", vm.takeUnsent(stream("two")))
        assertEquals("hello there", vm.takeUnsent(stream("one")))
        assertNull("once", vm.takeUnsent(stream("one")))

        vm.send(stream("one"), "from me")
        every { nostr.activeHexPubkey } returns "9".repeat(64)
        assertNull("another account's box", vm.takeUnsent(stream("one")))

        coEvery { chat.send(any(), any()) } returns null
        vm.send(stream("one"), "sent")
        assertNull(vm.takeUnsent(stream("one")))
    }

    @Test fun `a chat line nobody signed isn't blamed on the relays`() = runBlocking {
        coEvery { nostr.signEventAsync(any(), any(), any(), any(), any(), any(), any(), any()) } returns null
        assertEquals(LiveChatService.NOT_SIGNED, LiveChatService(config, nostr).send(stream("one"), "hi"))
    }

    @Test fun `a highlight that wasn't signed tells the dialog`() {
        coEvery { nostr.signEventAsync(any(), any(), any(), any(), any(), any(), any(), any()) } returns null
        val vm = ArticleReaderViewModel(
            androidx.lifecycle.SavedStateHandle(mapOf("noteId" to "e".repeat(64))),
            feed, nostr, config, mockk(relaxed = true), mockk(relaxed = true), mockk(relaxed = true),
        )
        var signed: Boolean? = null
        vm.publishHighlight(mockk<FeedNote>(relaxed = true), "passage", "context", "my thought") { signed = it }
        assertEquals(false, signed)
    }
}
