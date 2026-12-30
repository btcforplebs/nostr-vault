package com.nostrvault.service

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.local.CredentialStore
import com.nostrvault.data.remote.WebSocketClient
import com.nostrvault.relay.HavenConfig
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.unmockkAll
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.emptyFlow
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * Amber allows by what is inside a message: plain words and events are two permissions. Its answer here is
 * modelled on that (SignerProviderQuery.decrypt in Amber 7.3). With events not allowed, no private message
 * opens, and that must read as "waiting for your signer", never as messages that are broken.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class DMSignerLineTest {
    private val owner = "npub1owner"
    private val me = "a".repeat(64)
    private lateinit var service: DMService
    private var allowsEvents = false

    @Before
    fun setUp() {
        Dispatchers.setMain(UnconfinedTestDispatcher())
        mockkObject(CredentialStore, NIP44Service, NIP04Service)
        every { CredentialStore.getKeychainPassword(any()) } returns null
        every { CredentialStore.getNsec(any()) } returns null
        every { CredentialStore.getCredentialHexKey(any()) } returns null
        // "Sealed" here is the text with a mark in front, so the signer below sees what is inside.
        every { NIP44Service.encrypt(any(), any(), any()) } answers { SEALED + firstArg<String>() }
        every { NIP04Service.encrypt(any(), any(), any()) } answers { SEALED + firstArg<String>() }
        val amber = mockk<AmberSignerService>(relaxed = true)
        coEvery { amber.nip44Decrypt(any(), any(), any()) } answers { open(firstArg()) }
        coEvery { amber.nip04Decrypt(any(), any(), any()) } answers { open(firstArg()) }
        val nostr = mockk<NostrService>(relaxed = true)
        every { nostr.activeHexPubkey } returns me
        val config = MutableStateFlow(HavenConfig(ownerNpub = owner, accountSigningModes = mapOf(owner to "amber")))
        service = DMService(
            configStore = mockk<ConfigStore>(relaxed = true) {
                every { this@mockk.config } returns config
                every { accountSwitches } returns emptyFlow()
            },
            credentialStore = CredentialStore,
            nostrService = nostr,
            amberSignerService = amber,
            feedService = stubFeedService(),
        )
        service.signerOpensOurLine = ::opensOurs
    }

    private suspend fun opensOurs(kind: Int) = service.opensOurLine(kind) { "c".repeat(64) + ":" + "d".repeat(64) }

    @After
    fun tearDown() {
        unmockkAll()
        Dispatchers.resetMain()
    }

    private fun open(sealed: String): String? {
        if (!sealed.startsWith(SEALED)) return null
        return sealed.removePrefix(SEALED).takeIf { allowsEvents || !it.startsWith("{") }
    }

    private fun queueWraps(n: Int, content: String) = repeat(n) {
        service.pendingDecryptQueue.add(buildJsonObject {
            put("id", "$it".repeat(64)); put("kind", 1059); put("pubkey", "c".repeat(64)); put("content", content)
        })
    }

    @Test
    fun `messages a signer may not open wait for it, and are not called broken`() = runTest {
        queueWraps(4, SEALED + """{"kind":13}""")
        service.decryptPending()
        assertTrue("Messages must say they wait for the signer", service.decryptBlocked.value)
        assertEquals(4, service.pendingDecryptCount.value)
        assertEquals("none is broken", 0, service.setAsideForSigner.value)

        // Allowed in Amber: Retry gets through all of them.
        allowsEvents = true
        service.retryWaitingForSigner()
        assertFalse(service.decryptBlocked.value)
        assertEquals(0, service.pendingDecryptQueue.size)
    }

    @Test
    fun `a broken message is still set aside by a signer that may open events`() = runTest {
        allowsEvents = true
        queueWraps(2, "garbage")
        service.decryptPending()
        assertFalse(service.decryptBlocked.value)
        assertEquals(2, service.setAsideForSigner.value)
    }

    @Test
    fun `an old kind 4 message is words, so its line stays words`() = runTest {
        assertTrue(opensOurs(4))
        assertFalse(opensOurs(1059))
        allowsEvents = true
        assertTrue(opensOurs(1059))
    }

    @Test
    fun `old kind 4 messages open while the signer may not open events`() = runTest {
        queueWraps(4, SEALED + """{"kind":13}""")
        repeat(3) { service.pendingDecryptQueue.add(buildJsonObject {
            put("id", "${it + 5}".repeat(64)); put("kind", 4); put("pubkey", "c".repeat(64)); put("content", SEALED + "words")
        }) }
        service.decryptPending()
        assertEquals("only the refused kind waits", List(4) { 1059 }, service.pendingDecryptQueue.map { it.dmKind() })
        assertTrue(service.decryptBlocked.value)
        assertEquals(4, service.pendingDecryptCount.value)
    }

    private fun live(signedIn: Boolean) = service.liveExternalClients.add(
        mockk<WebSocketClient>(relaxed = true) { every { url } returns "$RELAY/"; every { relayAuthAccepted } returns signedIn
            every { connectionState } returns MutableStateFlow(WebSocketClient.ConnectionState.CONNECTED)
        },
    )

    @Test
    fun `a relay that was read is not asked about again while the live socket there is signed in`() {
        val marks = DMReadMarks(null).apply { readUpTo(RELAY, 1); DMStream.entries.forEach { finished(RELAY, it) } }
        service.readMarks.complete(marks)
        live(signedIn = false)
        service.noteDmSignIn(RELAY, DMReadAuth.Step.Ask("x"))
        assertEquals(setOf(RELAY), service.relaysNeedingSignIn.value)
        live(signedIn = true)
        service.noteDmSignIn(RELAY, DMReadAuth.Step.Ask("x"))
        assertEquals(emptySet<String>(), service.relaysNeedingSignIn.value)
    }

    @Test
    fun `the sign-in stays on offer while older messages are still missing`() {
        fun asks() = service.noteDmSignIn(RELAY, DMReadAuth.Step.Ask("x")).let { service.relaysNeedingSignIn.value }
        live(signedIn = true)
        assertEquals("the saved inbox is still loading", setOf(RELAY), asks())
        val marks = DMReadMarks(null)
        service.readMarks.complete(marks)
        assertEquals("not read yet", setOf(RELAY), asks())
        marks.readUpTo(RELAY, 1)
        assertEquals("the look back gave up on the signer", setOf(RELAY), asks())
        val going = readKey(service.switchGeneration, me, RELAY)
        service.relaysLookedBack.add(going)
        assertEquals("the look back is going", emptySet<String>(), asks())
        service.relaysLookedBack.remove(going)
        assertEquals(setOf(RELAY), asks())
        DMStream.entries.forEach { marks.finished(RELAY, it) }
        assertEquals("all of it was read", emptySet<String>(), asks())
    }

    @Test
    fun `a look back done on an earlier day says nothing about what came since`() {
        live(signedIn = true)
        service.readMarks.complete(DMReadMarks(null).apply { DMStream.entries.forEach { finished(RELAY, it) } })
        service.noteDmSignIn(RELAY, DMReadAuth.Step.Ask("x"))
        assertEquals(setOf(RELAY), service.relaysNeedingSignIn.value)
    }

    @Test
    fun `a tap the signer refuses says what to change, until one is allowed`() {
        val no = DMReadAuth.Step.GiveUp(DMReadAuth.NOT_SIGNED)
        service.noteDmSignIn(RELAY, no)
        assertEquals("nobody tapped", emptySet<String>(), service.signerRefusedSignIn.value)
        service.noteDmSignIn(RELAY, no, tapped = true)
        assertEquals(setOf(RELAY), service.signerRefusedSignIn.value)
        assertEquals("the tap is offered again", setOf(RELAY), service.relaysNeedingSignIn.value)
        service.noteDmSignIn(RELAY, DMReadAuth.Step.Resend(emptyList()), tapped = true)
        assertEquals(emptySet<String>(), service.signerRefusedSignIn.value)
        // A yes for one relay leaves the hint of another.
        service.noteDmSignIn(RELAY, no, tapped = true)
        service.noteDmSignIn("wss://other.example", DMReadAuth.Step.Resend(emptyList()), tapped = true)
        assertEquals(setOf(RELAY), service.signerRefusedSignIn.value)
    }

    private companion object {
        const val RELAY = "wss://relay.example"
        const val SEALED = "sealed:"
    }
}
