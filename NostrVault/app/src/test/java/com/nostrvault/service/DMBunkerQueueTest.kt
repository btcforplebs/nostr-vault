package com.nostrvault.service

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.local.CredentialStore
import com.nostrvault.relay.AccountBunkerConfig
import com.nostrvault.relay.HavenConfig
import com.nostrvault.relay.VerifiedEvents
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.unmockkAll
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.emptyFlow
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.concurrent.atomic.AtomicInteger

/** A message a bunker refuses, or never answers, waits with a notice and Retry instead of being dropped. */
@OptIn(ExperimentalCoroutinesApi::class)
class DMBunkerQueueTest {
    private val me = "a".repeat(64)
    private val bob = "b".repeat(64)
    private val main = java.util.concurrent.Executors.newSingleThreadExecutor().asCoroutineDispatcher()
    private lateinit var dir: File
    private lateinit var service: DMService
    private val asked = AtomicInteger()
    /** The signer's answer to one ciphertext: the words, or null for a no. */
    @Volatile private var signer: (String) -> String? = { "hello" }

    @Before
    fun setUp() {
        // One real thread, as the app's main thread: the inbox's writes rely on it.
        Dispatchers.setMain(main)
        dir = Files.createTempDirectory("dm-bunker").toFile()
        mockkObject(CredentialStore, VerifiedEvents, NIP46Service)
        every { CredentialStore.getKeychainPassword(any()) } returns null
        every { CredentialStore.getNsec(any()) } returns null
        every { CredentialStore.getCredentialHexKey(any()) } returns null
        every { VerifiedEvents.verify(any<JsonObject>(), any()) } returns true
        every { NIP46Service.isConnected } returns MutableStateFlow(true)
        every { NIP46Service.connectedPubkey } returns me
        coEvery { NIP46Service.nip04Decrypt(any(), any()) } answers { asked.incrementAndGet(); signer(secondArg()) }
        service = newService()
    }

    private fun bunker() = AccountBunkerConfig(
        bunkerURI = "bunker://${"d".repeat(64)}?relay=wss://relay.example",
        signerPubkey = "d".repeat(64),
        clientSecretKey = "e".repeat(64),
    )

    private fun newService(): DMService {
        val npub = "npub1owner"
        val config = MutableStateFlow(
            HavenConfig(
                ownerNpub = npub, appSupportDir = dir.absolutePath, dmRelays = emptyList(),
                accountSigningModes = mapOf(npub to "nip46"),
                accountBunkerConfigs = mapOf(npub to bunker()),
            ),
        )
        val configStore = mockk<ConfigStore>(relaxed = true)
        every { configStore.config } returns config
        every { configStore.accountSwitches } returns emptyFlow()
        every { configStore.activeAccountHexPubkey } returns MutableStateFlow(me)
        val nostr = mockk<NostrService>(relaxed = true)
        every { nostr.activeHexPubkey } returns me
        every { nostr.dmRelayLists } returns MutableStateFlow(emptyMap())
        every { nostr.relayLists } returns MutableStateFlow(emptyMap())
        return DMService(configStore, CredentialStore, nostr, mockk(relaxed = true), stubFeedService())
            .also { it.loadedCacheKey = me }
    }

    @After
    fun tearDown() {
        service.scope.cancel()
        unmockkAll()
        Dispatchers.resetMain()
        main.close()
        dir.deleteRecursively()
    }

    private fun cipher(n: Int): String {
        val e = java.util.Base64.getEncoder()
        return e.encodeToString(ByteArray(16) { n.toByte() }) + "?iv=" + e.encodeToString(ByteArray(16))
    }

    private fun event(n: Int, content: String = cipher(n)) = Json.parseToJsonElement(
        """{"id":"${n.toString(16).padStart(64, '0')}","pubkey":"$bob","kind":4,"created_at":${1000 + n},"content":"$content","tags":[["p","$me"]],"sig":"f"}""",
    ).jsonObject

    private suspend fun arrive(n: Int, content: String = cipher(n)) = service.handleIncomingNIP04(event(n, content), service.switchGeneration)
    private fun shown(s: DMService = service) = s.conversations.value.sumOf { it.messages.size }
    private suspend fun waitFor(check: () -> Boolean) =
        withTimeoutOrNull(5_000) { while (!check()) delay(10); true } ?: false
    private suspend fun idle() { delay(200); waitFor { !service.decryptDrainMutex.isLocked && !service.bunkerAsked.get() } }

    @Test
    fun `a signer that says yes opens them, and nothing is shown as waiting`() = runBlocking {
        for (n in 1..3) arrive(n)
        assertTrue(waitFor { shown() == 3 })
        idle()
        assertFalse(service.decryptBlocked.value)
        assertEquals(0, service.pendingDecryptCount.value)
    }

    @Test
    fun `refused messages wait, are not asked for again, and open on Retry`() = runBlocking {
        signer = { null }
        for (n in 1..5) arrive(n)
        assertTrue(waitFor { service.decryptBlocked.value })
        idle()
        assertEquals("all five wait", 5, service.pendingDecryptCount.value)
        val first = asked.get()
        assertTrue("a signer that is away was asked $first times", first <= 2)
        service.syncOnForeground()
        idle()
        assertEquals("the timed pass asked again", first, asked.get())

        signer = { "hello" }
        service.retryWaitingForSigner()
        assertEquals(5, shown())
        assertFalse(service.decryptBlocked.value)
        assertEquals(0, service.pendingDecryptCount.value)
    }

    @Test
    fun `one refused message doesn't hold up the others`() = runBlocking {
        signer = { if (it == cipher(2)) null else "hello" }
        for (n in 1..5) arrive(n)
        assertTrue(waitFor { shown() == 4 })
        idle()
        assertTrue(service.decryptBlocked.value)
        assertEquals(1, service.pendingDecryptCount.value)
    }

    @Test
    fun `what was refused is still there after the app was closed`() = runBlocking {
        signer = { null }
        for (n in 1..3) arrive(n)
        assertTrue(waitFor { service.decryptBlocked.value })
        idle()
        service.writePendingQueueNow()
        service.scope.cancel()

        signer = { "hello" }
        val next = newService()
        next.loadCachedConversations(next.switchGeneration)
        assertTrue(waitFor { shown(next) == 3 })
        next.scope.cancel()
    }

    @Test
    fun `a signer that throws has not opened anything`() = runBlocking {
        signer = { error("link broke") }
        arrive(1)
        assertTrue(waitFor { service.decryptBlocked.value })
        assertEquals(1, service.pendingDecryptQueue.size)
    }

    @Test
    fun `garbage never reaches the signer or the notice`() = runBlocking {
        arrive(1, "not encrypted at all")
        arrive(2, "")
        idle()
        assertEquals(0, asked.get())
        assertEquals(0, service.pendingDecryptCount.value)
        assertTrue(DMCiphertext.looksReal(4, cipher(1)))
        val wrap = java.util.Base64.getEncoder().encodeToString(ByteArray(120) { if (it == 0) 2 else 7 })
        assertTrue(DMCiphertext.looksReal(1059, wrap))
        assertFalse(DMCiphertext.looksReal(1059, wrap.drop(4)))
    }

    @Test
    fun `an away signer is tried once more after a while, and a yes clears the rest`() {
        var now = 0L
        val tries = DMBunkerTries { now }
        val queue = (1..4).map { event(it) }
        repeat(2) { tries.failed(tries.next(queue)!!, 30_000) }
        assertNull(tries.next(queue))
        assertTrue(tries.isBlocked(queue))
        now += DMBunkerTries.AWAY_MS
        val back = tries.next(queue)!!
        tries.opened(back)
        assertFalse(tries.isBlocked(queue - back))
        assertEquals(queue[0], tries.next(queue))
    }
}
