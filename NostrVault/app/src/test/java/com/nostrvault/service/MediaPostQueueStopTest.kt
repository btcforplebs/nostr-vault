package com.nostrvault.service

import android.content.Context
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.PostingAccount
import com.nostrvault.data.model.QueuedMediaPost
import com.nostrvault.data.model.ServerRefusal
import com.nostrvault.data.model.needsUser
import com.nostrvault.relay.HavenConfig
import com.nostrvault.ui.notification.ErrorStyle
import com.nostrvault.ui.notification.NotificationManager
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkStatic
import io.mockk.unmockkAll
import io.mockk.verify
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** A waiting post that every server refused or lost stops, and the person is told; one still waiting says nothing. */
@OptIn(ExperimentalCoroutinesApi::class)
class MediaPostQueueStopTest {
    @get:Rule val folder = TemporaryFolder()
    private val sha = "d".repeat(64)
    private val a = "https://a.example"
    private val b = "https://b.example"
    private val asked = mutableListOf<List<String>>()
    private val notices = mockk<NotificationManager>(relaxed = true)
    private val upload = mockk<BlossomService>(relaxed = true)

    @Before fun on() { Dispatchers.setMain(Dispatchers.Unconfined) }
    @After fun off() { Dispatchers.resetMain(); unmockkAll(); BlossomRefusals.clear(sha) }

    /** Runs one try; [says] is what each asked server records. */
    private fun tryOnce(refusedBy: List<ServerRefusal>, says: (String) -> Unit): QueuedMediaPost {
        val config = mockk<ConfigStore>(relaxed = true)
        every { config.config } returns MutableStateFlow(HavenConfig(ownerNpub = "npub1me", blossomMirrors = listOf(a, b)))
        val nostr = mockk<NostrService>(relaxed = true)
        every { nostr.lockPostingAccount() } returns PostingAccount.Lock("npub1me", "a".repeat(64))
        mockkStatic("com.nostrvault.service.BlossomServiceLocalUploadKt")
        coEvery { upload.hostLocalBlob(any(), any(), any(), any(), any()) } coAnswers {
            val servers = arg<List<String>>(3)
            asked += servers
            servers.forEach(says)
            null
        }
        val context = mockk<Context>(relaxed = true)
        every { context.filesDir } returns folder.root
        val queue = MediaPostQueue(context, config, upload, nostr, mockk(relaxed = true), notices)
        queue.enqueue(QueuedMediaPost(accountNpub = "npub1me", body = "gm", baseTags = emptyList(),
            media = listOf(QueuedMediaPost.Media(sha256 = sha, refusedBy = refusedBy))))
        val end = System.currentTimeMillis() + 10_000
        while (queue.posts.value.single().media.single().refusedBy == refusedBy && System.currentTimeMillis() < end) Thread.sleep(20)
        Thread.sleep(200) // the message follows the saved state
        return queue.posts.value.single()
    }

    @Test fun `the second server's no stops the post, and the message names both`() {
        val post = tryOnce(listOf(ServerRefusal(a, 404, lost = true))) { BlossomRefusals.record(sha, it, 413) }
        assertEquals("a just lost it, so only b is asked", listOf(listOf(b)), asked)
        assertTrue(post.needsUser)
        assertEquals(listOf(a, b), post.stoppedBy.map { it.server })
        verify(exactly = 1) {
            notices.showError(match { "a.example and b.example didn't keep the file" in it }, ErrorStyle.ERROR, any(), true)
        }
    }

    @Test fun `a post that will try again says nothing`() {
        val post = tryOnce(emptyList()) { if (it == a) BlossomRefusals.record(sha, it, 404, lost = true) }
        assertEquals(listOf(listOf(a, b)), asked)
        assertFalse(post.needsUser)
        verify(exactly = 0) { notices.showError(any(), any(), any(), any()) }
    }
}
