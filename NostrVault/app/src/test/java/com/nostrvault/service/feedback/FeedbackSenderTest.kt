package com.nostrvault.service.feedback

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.local.CredentialStore
import com.nostrvault.relay.HavenConfig
import com.nostrvault.service.DMMessage
import com.nostrvault.service.DMSendState
import com.nostrvault.service.DMService
import com.nostrvault.service.NostrService
import com.nostrvault.service.addMessageToConversation
import com.nostrvault.service.setSendState
import com.nostrvault.service.stubFeedService
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import io.mockk.spyk
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.emptyFlow
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Test

/** One tap is one private message from the account in use, followed until a relay takes it or none does. */
@OptIn(ExperimentalCoroutinesApi::class)
class FeedbackSenderTest {
    private val me = "b".repeat(64)
    private val someoneElse = "c".repeat(64)
    private val to = FeedbackForm.RECIPIENT
    private val dispatcher = StandardTestDispatcher()
    private var active = me
    private lateinit var service: DMService
    private lateinit var senderScope: CoroutineScope
    private lateinit var sender: FeedbackSender

    /** What was handed to the private message code: words, recipient, account. */
    private val sent = mutableListOf<Triple<String, String, String?>>()
    private var signing: suspend () -> Unit = {}

    @Before fun setUp() {
        Dispatchers.setMain(dispatcher)
        val configStore = mockk<ConfigStore>(relaxed = true)
        every { configStore.config } returns MutableStateFlow(HavenConfig(ownerNpub = "npub1owner"))
        every { configStore.accountSwitches } returns emptyFlow()
        val nostrService = mockk<NostrService>(relaxed = true) { every { activeHexPubkey } answers { active } }
        service = spyk(DMService(configStore, CredentialStore, nostrService, mockk(relaxed = true), stubFeedService()))
        service.loadedCacheKey = me
        coEvery { service.sendDM(any(), any(), any(), any(), any(), any()) } coAnswers {
            signing()
            sent += Triple(firstArg(), secondArg(), arg(5))
            service.addMessageToConversation(
                secondArg(),
                DMMessage("m${sent.size}", firstArg(), 1_700_000_000L + sent.size, me, isFromMe = true, sendState = DMSendState.SENDING),
            )
        }
        senderScope = CoroutineScope(dispatcher)
        sender = FeedbackSender(service, nostrService, senderScope)
    }

    @After fun tearDown() {
        senderScope.cancel()
        service.scope.cancel()
        Dispatchers.resetMain()
    }

    private fun bubbles() = service._conversations.value.firstOrNull { it.id == to }?.messages.orEmpty().map { it.id }

    @Test fun `one tap is one message to Nostr Vault, sent once a relay took it`() = runTest(dispatcher) {
        sender.send("Search works")
        sender.send("Search works") // a second tap meanwhile
        assertEquals(FeedbackProgress.Signing, sender.progress.value)
        runCurrent()
        assertEquals(listOf(Triple("Search works", to, me)), sent)
        assertEquals(FeedbackProgress.Sending, sender.progress.value)
        service.setSendState(me, to, "m1", null)
        runCurrent()
        assertEquals(FeedbackProgress.Sent, sender.progress.value)
    }

    @Test fun `refused everywhere it says why, and the next try takes its place`() = runTest(dispatcher) {
        sender.send("Search works")
        runCurrent()
        service.setSendState(me, to, "m1", DMSendState.FAILED, "None of their 2 relays took it.")
        runCurrent()
        assertEquals(FeedbackProgress.Failed("None of their 2 relays took it."), sender.progress.value)

        sender.send("Search works")
        runCurrent()
        assertEquals(listOf("m2"), bubbles())
        assertEquals(FeedbackProgress.Sending, sender.progress.value)
    }

    @Test fun `a signer that says no is a failure with its words`() = runTest(dispatcher) {
        signing = { throw Exception("Failed to create recipient wrap via Amber") }
        sender.send("Search works")
        runCurrent()
        assertEquals(FeedbackProgress.Failed("Failed to create recipient wrap via Amber"), sender.progress.value)
        assertEquals(emptyList<String>(), bubbles())
    }

    @Test fun `nothing goes out before this account's messages are open`() = runTest(dispatcher) {
        service.loadedCacheKey = someoneElse
        sender.send("Search works")
        runCurrent()
        assertEquals(FeedbackProgress.Failed(FeedbackSender.NOT_READY), sender.progress.value)
        assertEquals(0, sent.size)
    }

    @Test fun `an account switch while it is on its way never reads as sent`() = runTest(dispatcher) {
        sender.send("Search works")
        runCurrent()
        active = someoneElse
        service._conversations.value = emptyList()
        runCurrent()
        assertEquals(FeedbackProgress.Failed(FeedbackSender.SWITCHED_ACCOUNT), sender.progress.value)
    }

    @Test fun `closing the form while it signs doesn't bring its result into the next one`() = runTest(dispatcher) {
        val approve = CompletableDeferred<Unit>()
        signing = { approve.await() }
        sender.send("Search works")
        runCurrent()
        sender.reset()
        approve.complete(Unit)
        runCurrent()
        assertEquals(FeedbackProgress.Idle, sender.progress.value)
    }
}
