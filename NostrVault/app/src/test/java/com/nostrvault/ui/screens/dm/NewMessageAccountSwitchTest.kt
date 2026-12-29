package com.nostrvault.ui.screens.dm

import androidx.lifecycle.SavedStateHandle
import androidx.lifecycle.ViewModelStore
import com.nostrvault.service.DMService
import com.nostrvault.service.NostrService
import com.nostrvault.ui.components.WrittenAs
import com.nostrvault.ui.screens.BlossomMediaItem
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import io.mockk.verify
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestCoroutineScheduler
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/** New Message goes out from the account it was written on, or stays in the box (AN1 bug 1). */
@OptIn(ExperimentalCoroutinesApi::class)
class NewMessageAccountSwitchTest {
    private val alice = "a".repeat(64)
    private val bob = "b".repeat(64)
    private val them = "c".repeat(64)
    private val scheduler = TestCoroutineScheduler()
    private var active = alice
    /** What went out: as whom, and the words or link. */
    private val sent = mutableListOf<Pair<String, String>>()
    private var afterSend: () -> Unit = {}
    private val dmService = mockk<DMService>(relaxed = true)
    private val notes = mockk<com.nostrvault.ui.notification.NotificationManager>(relaxed = true)
    private lateinit var vm: NewMessageViewModel

    @Before fun setUp() {
        Dispatchers.setMain(StandardTestDispatcher(scheduler))
        coEvery { dmService.sendMessage(any(), any(), any(), any(), any(), any()) } coAnswers {
            sent += active to secondArg<String>()
            afterSend()
        }
        every { dmService.scope } returns CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
        vm = NewMessageViewModel(
            savedStateHandle = SavedStateHandle(mapOf("pubkey" to them)),
            context = mockk(relaxed = true),
            dmService = dmService,
            nostrService = mockk<NostrService>(relaxed = true) {
                every { profiles } returns MutableStateFlow(emptyMap())
                every { activeHexPubkey } answers { active }
            },
            blossomService = mockk(relaxed = true),
            feedService = mockk(relaxed = true),
            notificationManager = notes,
            vaultMedia = mockk(relaxed = true),
        )
    }

    @After fun tearDown() = Dispatchers.resetMain()

    private fun hosted(n: Int) = BlossomMediaItem(
        sha256 = "$n".repeat(64), displayUrl = "https://media.example.com/$n.jpg", localFile = null,
        mimeType = "image/jpeg", size = 1, uploaded = 1, lastModified = null, isLocal = false,
    )

    @Test fun `typed as one account and sent after a switch, nothing goes and the text stays`() = runTest(scheduler) {
        vm.setMessageText("for alice's friend")
        active = bob
        var closed = false
        vm.send { closed = true }
        testScheduler.advanceUntilIdle()
        assertEquals(emptyList<Pair<String, String>>(), sent)
        assertEquals("for alice's friend", vm.messageText.value)
        assertEquals(WrittenAs.NOT_SENT, vm.sendError.value)
        assertFalse(closed)

        active = alice
        vm.send { closed = true }
        testScheduler.advanceUntilIdle()
        assertEquals(listOf(alice to "for alice's friend"), sent)
        assertTrue(closed)
    }

    @Test fun `a switch between photos stops the rest, and they stay attached`() = runTest(scheduler) {
        vm.setMessageText("three photos")
        vm.attachVault(listOf(hosted(1), hosted(2), hosted(3)))
        afterSend = { if (sent.size == 2) active = bob } // the words and the first photo went
        var closed = false
        vm.send { closed = true }
        testScheduler.advanceUntilIdle()
        assertEquals(listOf(alice, alice), sent.map { it.first })
        assertEquals(2, vm.attachments.value.size)
        assertEquals("the words went", "", vm.messageText.value)
        assertFalse(closed)

        vm.send { closed = true }
        testScheduler.advanceUntilIdle()
        assertEquals("still not as bob", 2, sent.size)

        active = alice
        vm.send { closed = true }
        testScheduler.advanceUntilIdle()
        assertEquals(List(4) { alice }, sent.map { it.first })
        assertEquals("each went once", 4, sent.map { it.second }.toSet().size)
        assertTrue(closed)
    }

    @Test fun `an emptied box is the next account's to write in`() = runTest(scheduler) {
        vm.setMessageText("oops")
        vm.setMessageText("")
        active = bob
        vm.setMessageText("from bob")
        vm.send {}
        testScheduler.advanceUntilIdle()
        assertEquals(listOf(bob to "from bob"), sent)
        assertNull(vm.sendError.value)
    }

    private fun close() = ViewModelStore().apply { put("page", vm) }.clear()

    @Test fun `Back while it goes out doesn't stop it`() = runTest(scheduler) {
        val answer = CompletableDeferred<Unit>()
        coEvery { dmService.sendMessage(any(), any(), any(), any(), any(), any()) } coAnswers {
            answer.await()
            sent += active to secondArg<String>()
        }
        vm.setMessageText("two photos")
        vm.attachVault(listOf(hosted(1), hosted(2)))
        var opened = false
        vm.send { opened = true }
        testScheduler.advanceUntilIdle()
        close()
        answer.complete(Unit)
        testScheduler.advanceUntilIdle()
        assertEquals("the words and both photos", 3, sent.size)
        assertFalse("the chat isn't opened over the page you went to", opened)
        verify(exactly = 0) { notes.showError(any()) }
    }

    @Test fun `one that fails after Back says so, and the words wait in that chat`() = runTest(scheduler) {
        val answer = CompletableDeferred<Unit>()
        coEvery { dmService.sendMessage(any(), any(), any(), any(), any(), any()) } coAnswers {
            answer.await()
            throw RuntimeException("no relay")
        }
        vm.setMessageText("hello")
        vm.send {}
        testScheduler.advanceUntilIdle()
        close()
        answer.complete(Unit)
        testScheduler.advanceUntilIdle()
        verify { notes.showError(match { "didn't send" in it }) }
        assertNull("bob's chat with them", DMHeldDrafts.take(bob, them))
        assertEquals("hello", DMHeldDrafts.take(alice, them)?.text)
    }
}
