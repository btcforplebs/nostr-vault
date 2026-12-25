package com.nostrvault.ui.screens.dm

import androidx.lifecycle.SavedStateHandle
import androidx.lifecycle.ViewModelStore
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.service.DMService
import com.nostrvault.service.NostrService
import com.nostrvault.ui.screens.BlossomMediaItem
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/** A message being written in the right-hand pane is still there when its chat opens again. */
@OptIn(ExperimentalCoroutinesApi::class)
class DMPaneDraftTest {
    private val alice = "a".repeat(64)
    private val bob = "b".repeat(64)
    private val them = "c".repeat(64)
    private val active = MutableStateFlow(alice)
    private val dmService = mockk<DMService>(relaxed = true)
    private val stores = mutableListOf<ViewModelStore>()

    @Before fun setUp() {
        Dispatchers.setMain(UnconfinedTestDispatcher())
        every { dmService.messagesForConversation(any()) } returns MutableStateFlow(emptyList())
        every { dmService.pendingDecryptCount } returns MutableStateFlow(0)
        every { dmService.dmUnavailable } returns MutableStateFlow(null)
        every { dmService.scope } returns CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    }

    @After fun tearDown() {
        stores.forEach { it.clear() }
        listOf(alice, bob).forEach { DMHeldDrafts.take(it, them) }
        Dispatchers.resetMain()
    }

    private fun open(pane: Boolean, who: String = them): Pair<DMThreadViewModel, ViewModelStore> {
        val nostr = mockk<NostrService>(relaxed = true) { every { profiles } returns MutableStateFlow(emptyMap()) }
        val config = mockk<ConfigStore>(relaxed = true) { every { activeAccountHexPubkey } returns active }
        val vm = DMThreadViewModel(
            savedStateHandle = SavedStateHandle(mapOf("pubkey" to who) + if (pane) mapOf(DMThreadViewModel.IN_PANE to true) else emptyMap()),
            context = mockk(relaxed = true), vaultMedia = mockk(relaxed = true),
            nip04Banner = com.nostrvault.data.local.Nip04BannerStore(mockk<android.content.SharedPreferences>(relaxed = true)),
            dmService = dmService, nostrService = nostr, configStore = config, blossomService = mockk(relaxed = true),
            notificationManager = mockk(relaxed = true),
        )
        return vm to ViewModelStore().also { it.put("thread", vm); stores += it }
    }

    private fun photo() = BlossomMediaItem(
        sha256 = "1".repeat(64), displayUrl = "https://media.example.com/1.jpg", localFile = null,
        mimeType = "image/jpeg", size = 1, uploaded = 1, lastModified = null, isLocal = false,
    )

    @Test fun `words and photos come back when the pane closed`() {
        val (vm, pane) = open(pane = true)
        vm.setMessageText("half a message")
        vm.attachVault(listOf(photo()))
        pane.clear()
        val (other, _) = open(pane = true, who = "d".repeat(64))
        assertEquals("another chat's box", "", other.messageField.text.toString())
        val (again, _) = open(pane = false)
        assertEquals("half a message", again.messageField.text.toString())
        assertEquals(1, again.attachments.value.size)
    }

    @Test fun `they are the account's that wrote them`() {
        val (vm, pane) = open(pane = true)
        vm.setMessageText("alice's")
        pane.clear()
        active.value = bob
        assertEquals("", open(pane = true).first.messageField.text.toString())
        active.value = alice
        assertEquals("alice's", open(pane = true).first.messageField.text.toString())
    }

    @Test fun `a switch with the pane open still drops them`() {
        val (vm, pane) = open(pane = true)
        vm.setMessageText("alice's")
        active.value = bob
        pane.clear()
        assertEquals("", open(pane = true).first.messageField.text.toString())
        active.value = alice
        assertEquals("", open(pane = true).first.messageField.text.toString())
    }

    @Test fun `a sent message doesn't come back`() {
        val (vm, pane) = open(pane = true)
        vm.setMessageText("hello")
        vm.sendMessage()
        pane.clear()
        assertEquals("", open(pane = true).first.messageField.text.toString())
    }

    @Test fun `one that fails after the chat was left is back in its box`() {
        val answer = CompletableDeferred<Unit>()
        coEvery { dmService.sendMessage(any(), any(), any(), any(), any(), any()) } coAnswers { answer.await(); throw RuntimeException("no relay") }
        val (vm, page) = open(pane = false)
        vm.setMessageText("hello")
        vm.sendMessage()
        assertTrue(vm.isSending.value)
        page.clear()
        answer.complete(Unit)
        assertEquals("hello", open(pane = false).first.messageField.text.toString())
    }
}
