package com.nostrvault.service

import android.content.ContentResolver
import android.content.Context
import android.database.Cursor
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.local.CredentialStore
import com.nostrvault.data.remote.WebSocketClient
import com.nostrvault.relay.HavenConfig
import com.nostrvault.ui.screens.dm.DMSignerWaiting
import io.mockk.coEvery
import io.mockk.coVerify
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.unmockkObject
import io.mockk.verify
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.emptyFlow
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * The phone's own /chat relay asks for a login on every connection (#2901). With no standing permission in Amber each
 * reconnect opened Amber; now only the user's tap on Messages' "Sign in" does. The real [AmberSignerService] runs
 * here, with Amber's silent answer and its screen faked.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class ChatSignInTest {
    private val owner = "a".repeat(64)
    // No server on port 1 and no real relay: startListening's own sockets reach nobody.
    private val config = MutableStateFlow(
        HavenConfig(
            ownerNpub = owner, signingMode = "amber", relayPort = 1,
            dmRelays = listOf("wss://relay.invalid"), feedRelays = listOf("wss://relay.invalid"),
        )
    )
    private val configStore = mockk<ConfigStore>(relaxed = true) {
        every { config } returns this@ChatSignInTest.config
        every { accountSwitches } returns emptyFlow()
        every { activeAccountHexPubkey } returns MutableStateFlow(owner)
    }

    /** Amber's standing permission: it signs without its screen. */
    @Volatile private var granted = false
    private val resolver = mockk<ContentResolver> {
        every { query(any(), any(), any(), any(), any()) } answers {
            if (!granted) null else mockk<Cursor>(relaxed = true) {
                every { moveToFirst() } returns true
                every { getColumnIndex("rejected") } returns -1
                every { getColumnIndex("event") } returns 0
                every { getString(0) } returns "signed"
            }
        }
    }
    private val amber = AmberSignerService(mockk<Context> { every { contentResolver } returns resolver }, configStore)
    private val signed = NostrEvent(
        id = "e".repeat(64), pubkey = owner, createdAt = 1, kind = 22242, tags = emptyList(), content = "", sig = "f".repeat(128),
    )
    private val socket = mockk<WebSocketClient>(relaxed = true)
    private lateinit var service: DMService

    @Before
    fun setUp() {
        Dispatchers.setMain(UnconfinedTestDispatcher())
        mockkObject(CredentialStore, AmberResultBridge)
        every { CredentialStore.getKeychainPassword(any()) } returns null
        every { CredentialStore.getNsec(any()) } returns null
        every { CredentialStore.getCredentialHexKey(any()) } returns null
        userSays(yes = false)
        val nostr = mockk<NostrService>(relaxed = true)
        every { nostr.activeHexPubkey } returns owner
        every { nostr.relayLists } returns MutableStateFlow(emptyMap())
        every { nostr.dmRelayLists } returns MutableStateFlow(emptyMap())
        // As NostrServiceSigning routes an owner-forced event in Amber mode.
        coEvery { nostr.signEventAsync(any(), any(), any(), any(), any(), any(), any(), any()) } coAnswers {
            check(arg<Boolean>(4)) { "/chat only takes the owner's login" }
            amber.signEvent("{}", asOwner = true, silentOnly = arg(6))?.let { signed } ?: throw IllegalStateException("Amber signer failed")
        }
        service = DMService(configStore, CredentialStore, nostr, amber, stubFeedService())
        service.inboxClient = socket
    }

    @After
    fun tearDown() {
        runBlocking { service.scope.coroutineContext[Job]!!.cancelAndJoin() }
        unmockkObject(CredentialStore, AmberResultBridge)
        Dispatchers.resetMain()
    }

    private fun userSays(yes: Boolean) = coEvery { AmberResultBridge.launchAndAwait(any(), any()) } returns AmberResultBridge.AmberResult(
        resultCode = if (yes) android.app.Activity.RESULT_OK else android.app.Activity.RESULT_CANCELED,
        event = if (yes) "signed" else null, rejected = !yes,
    )

    /** A /chat connection's challenge, answered as far as it goes by itself. */
    private fun connects(challenge: String) = settled { service.handleChatRelayMessage("""["AUTH","$challenge"]""", service.switchGeneration) }
    private fun taps() = settled { service.signInToChat() }
    private fun relayAccepts() = service.handleChatRelayMessage("""["OK","${signed.id}",true,""]""", service.switchGeneration)

    private fun settled(act: () -> Unit) = runBlocking {
        val job = service.scope.coroutineContext[Job]!!
        val before = job.children.toSet()
        act()
        (job.children.toSet() - before).forEach { it.join() }
    }

    private fun screens(n: Int) = coVerify(exactly = n) { AmberResultBridge.launchAndAwait(any(), any()) }
    private fun logins(n: Int) = verify(exactly = n) { socket.send(match { it.startsWith("[\"AUTH\"") }) }
    private fun banner() = DMSignerWaiting.banner(service.chatSignInWaiting.value, service.decryptBlocked.value, service.pendingDecryptCount.value)

    @Test
    fun `without permission no connection opens Amber, a tap does`() {
        connects("one")
        connects("two")
        screens(0)
        logins(0)
        userSays(yes = true)
        taps()
        // The permission screen, then this signature's own.
        screens(2)
        logins(1)
    }

    @Test
    fun `with permission each connection logs in by itself`() {
        granted = true
        connects("one")
        connects("two")
        screens(0)
        logins(2)
        assertEquals(DMSignerWaiting.Banner.NONE, banner())
    }

    @Test
    fun `the banner shows with no message waiting and goes once signed in`() {
        connects("one")
        assertEquals(0, service.pendingDecryptCount.value)
        assertEquals(DMSignerWaiting.Banner.SIGN_IN, banner())
        userSays(yes = true)
        taps()
        relayAccepts()
        assertEquals(DMSignerWaiting.Banner.NONE, banner())
        verify { socket.send(match { it.startsWith("[\"REQ\",\"dm-nip17\"") }) }
        // The relay repeating this connection's challenge doesn't bring it back.
        connects("one")
        assertEquals(DMSignerWaiting.Banner.NONE, banner())
    }

    @Test
    fun `after a no, nothing opens Amber until the next tap, reconnects included`() {
        connects("one")
        assertEquals("nobody tapped yet", emptySet<String>(), service.signerRefusedSignIn.value)
        taps()
        screens(2)
        assertEquals(DMSignerWaiting.Banner.SIGN_IN, banner())
        assertEquals("the banner says what to change in Amber", setOf(PHONE_CHAT), service.signerRefusedSignIn.value)
        connects("one")
        connects("two")
        connects("three")
        screens(2)
        logins(0)
        assertEquals(DMSignerWaiting.Banner.SIGN_IN, banner())
        // The permission screen is once a session: this tap opens the signature's only.
        taps()
        screens(3)
    }

    @Test
    fun `a login signed for a connection that is gone is not sent`() {
        connects("one")
        coEvery { AmberResultBridge.launchAndAwait(any(), any()) } answers {
            service.chatSignIn.clear()
            AmberResultBridge.AmberResult(resultCode = android.app.Activity.RESULT_OK, event = "signed")
        }
        taps()
        logins(0)
        assertFalse(service.chatSignInWaiting.value)
    }

    @Test
    fun `an account switch and a relay that needs no login clear the banner`() {
        connects("one")
        assertTrue(service.chatSignInWaiting.value)
        service.startListening() // what an account switch runs
        assertFalse(service.chatSignInWaiting.value)

        service.inboxClient = socket
        connects("two")
        assertTrue(service.chatSignInWaiting.value)
        config.value = config.value.copy(useExternalRelay = true)
        service.sendChatNip17Req() // what such a relay gets on connect
        assertFalse(service.chatSignInWaiting.value)
    }

    @Test
    fun `messages waiting for the signer keep their own banner`() {
        assertEquals(DMSignerWaiting.Banner.MESSAGES, DMSignerWaiting.banner(signInWaiting = false, blocked = true, pending = 2))
        assertEquals(DMSignerWaiting.Banner.NONE, DMSignerWaiting.banner(signInWaiting = false, blocked = true, pending = 0))
        assertEquals(DMSignerWaiting.Banner.SIGN_IN, DMSignerWaiting.banner(signInWaiting = true, blocked = true, pending = 2))
    }
}
