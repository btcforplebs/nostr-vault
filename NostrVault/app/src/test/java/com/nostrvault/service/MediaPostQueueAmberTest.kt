package com.nostrvault.service

import android.content.Context
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.PostingAccount
import com.nostrvault.data.model.QueuedMediaPost
import com.nostrvault.data.model.needsUser
import com.nostrvault.data.model.nextAttemptAt
import com.nostrvault.relay.HavenConfig
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import io.mockk.verify
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.util.concurrent.atomic.AtomicInteger

/** A waiting post whose signature is declined in Amber: kept, not asked again by itself, sent when the person taps send. */
@OptIn(ExperimentalCoroutinesApi::class)
class MediaPostQueueAmberTest {
    @get:Rule val tmp = TemporaryFolder()

    private val me = "npub1me"
    private val asked = AtomicInteger()
    @Volatile private var signer: () -> NostrEvent? = { null }
    private val event = NostrEvent("e".repeat(64), "f".repeat(64), 1_793_000_000, 1, emptyList(), "hi", "s")
    private val nostr = mockk<NostrService>(relaxed = true) {
        every { lockPostingAccount() } returns PostingAccount.Lock(me, "f".repeat(64))
        coEvery { signEventAsync(any(), any(), any(), any(), any(), any(), any(), any()) } answers {
            asked.incrementAndGet()
            signer()
        }
    }

    @Before fun setUp() = Dispatchers.setMain(UnconfinedTestDispatcher())
    @After fun tearDown() = Dispatchers.resetMain()

    private fun queue(): MediaPostQueue {
        val context = mockk<Context>(relaxed = true) { every { filesDir } returns tmp.root }
        val config = mockk<ConfigStore>(relaxed = true) { every { config } returns MutableStateFlow(HavenConfig(ownerNpub = me)) }
        return MediaPostQueue(context, config, mockk(relaxed = true), nostr, mockk(relaxed = true), mockk(relaxed = true))
    }

    /** Its media is hosted already: only the post's own signature is left. */
    private val post = QueuedMediaPost(
        accountNpub = me,
        body = "hi",
        media = listOf(QueuedMediaPost.Media(sha256 = "a".repeat(64), url = "https://m.example/a.jpg")),
        baseTags = emptyList(),
    )

    private fun waitFor(what: String, done: () -> Boolean) {
        val end = System.currentTimeMillis() + 5_000
        while (!done()) {
            assertTrue("never: $what", System.currentTimeMillis() < end)
            Thread.sleep(10)
        }
    }

    @Test
    fun `declined in Amber it is kept, stops asking, and goes when sent by hand`() {
        signer = { throw SignerRejectedException() }
        val queue = queue()
        queue.enqueue(post)
        waitFor("held") { queue.posts.value.single().signerSaidNo }

        val held = queue.posts.value.single()
        assertEquals("hi", held.body)
        assertTrue(held.needsUser)
        assertNull("a next try is planned", held.nextAttemptAt)
        Thread.sleep(200)
        listOf("timer", "network", "start").forEach { queue.retryAll(it); Thread.sleep(100) }
        assertEquals("asked again", 1, asked.get())
        // A relaunch keeps it, still held.
        assertTrue(queue().posts.value.single().signerSaidNo)

        signer = { event }
        queue.sendNow()
        waitFor("sent") { queue.posts.value.isEmpty() }
        assertEquals(2, asked.get())
        verify(exactly = 1) { nostr.postEvent(event, any()) }
    }

    @Test
    fun `no answer from Amber keeps it and tries again later`() {
        signer = { throw IllegalStateException("Amber signer failed") }
        val queue = queue()
        queue.enqueue(post)
        waitFor("asked") { asked.get() == 1 }
        Thread.sleep(200)
        val waiting = queue.posts.value.single()
        assertFalse(waiting.signerSaidNo)
        assertNotNull(waiting.nextAttemptAt)
    }
}
