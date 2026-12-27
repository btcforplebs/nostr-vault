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

    /** Whether the signer opens a line of our own, by kind. */
    @Volatile private var opensOurs: (Int) -> Boolean = { runCatching { signer("ours") }.getOrNull() != null }
    private val checks = AtomicInteger()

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
            .also { it.loadedCacheKey = me; it.signerOpensOurLine = { kind -> checks.incrementAndGet(); opensOurs(kind) } }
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
        assertTrue("a signer that is away was asked $first times", first <= 2 && checks.get() == 1)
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
    fun `one message a working signer refuses twice holds nothing up, and stays for Retry`() = runBlocking {
        signer = { if (it == cipher(2)) null else "hello" }
        for (n in 1..5) arrive(n)
        assertTrue(waitFor { shown() == 4 })
        idle()
        assertFalse(service.decryptBlocked.value)
        assertEquals(0, service.pendingDecryptCount.value)
        assertEquals("still saved", 1, service.pendingDecryptQueue.size)
        assertEquals("Messages says so, with Try again", 1, service.setAsideForSigner.value)
        val before = asked.get()
        service.syncOnForeground(returned = true)
        idle()
        assertEquals("only a tap asks for it again", before, asked.get())
        signer = { "hello" }
        service.retryWaitingForSigner()
        assertEquals(5, shown())
        assertEquals(0, service.setAsideForSigner.value)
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
    fun `pairs of broken messages don't stop the real ones, and stop being asked for`() = runBlocking {
        val bad = (1..13).filter { it % 3 != 0 }.map(::cipher).toSet()
        signer = { if (it in bad) null else "hello" }
        opensOurs = { true }
        for (n in 1..13) arrive(n)
        assertTrue(waitFor { shown() == 4 })
        idle()
        assertFalse("broken ones raise no banner", service.decryptBlocked.value)
        assertEquals(0, service.pendingDecryptCount.value)
        val before = asked.get()
        assertTrue("asked $before times", before <= 4 + 2 * bad.size)
        arrive(20)
        assertTrue(waitFor { shown() == 5 })
        idle()
        assertEquals("only the new one", before + 1, asked.get())
        assertEquals("still saved, for Retry or the next start", bad.size, service.pendingDecryptQueue.size)
    }

    @Test
    fun `a signer's short hiccup loses nothing`() = runBlocking {
        // Two noes that were the signer's own trouble; it opens our line, and then them.
        val noes = AtomicInteger(2)
        signer = { if (noes.getAndDecrement() > 0) null else "hello" }
        opensOurs = { true }
        for (n in 1..5) arrive(n)
        assertTrue(waitFor { shown() == 5 })
        idle()
        assertFalse(service.decryptBlocked.value)
        assertTrue(service.pendingDecryptQueue.isEmpty())
    }

    @Test
    fun `a message too big for a bunker's relay is counted, never asked for, and holds nothing up`() = runBlocking {
        val e = java.util.Base64.getEncoder()
        val big = e.encodeToString(ByteArray(36_000)) + "?iv=" + e.encodeToString(ByteArray(16))
        val askedFor = java.util.Collections.synchronizedSet(HashSet<String>())
        signer = { askedFor += it; "hello" }
        for (n in 1..8) arrive(n, big)
        arrive(9)
        assertTrue(waitFor { shown() == 1 })
        idle()
        assertEquals(setOf(cipher(9)), askedFor)
        assertEquals(8, service.tooBigForSigner.value)
        assertEquals(0, service.pendingDecryptCount.value)
        assertFalse(service.decryptBlocked.value)
    }

    @Test
    fun `a silent signer is asked for our line, and a message it alone stays silent about is left`() {
        var now = 0L
        val tries = DMBunkerTries(clock = { now })
        val queue = (3 downTo 1).map { event(it) } // newest first
        tries.failed(tries.next(queue)!!, 60_000)
        assertEquals("nothing else goes in first", null, tries.next(queue))
        assertEquals(4, tries.toCheck(queue))
        tries.checked(4, opens = true)
        // Asked once more; silent again, and our line opens again.
        assertEquals(queue[0], tries.next(queue))
        tries.failed(queue[0], 60_000)
        tries.checked(tries.toCheck(queue)!!, opens = true)
        assertEquals(queue[1], tries.next(queue))
        assertFalse(tries.isBlocked(queue))
    }

    @Test
    fun `an away signer is tried with our own line after a while, and a yes goes on with all`() {
        var now = 0L
        val tries = DMBunkerTries(clock = { now })
        val queue = (4 downTo 1).map { event(it) } // newest first
        repeat(2) { tries.failed(tries.next(queue)!!, 100) }
        tries.checked(tries.toCheck(queue)!!, opens = false)
        assertNull(tries.next(queue))
        assertNull(tries.toCheck(queue))
        assertTrue(tries.isBlocked(queue))
        now += DMBunkerTries.AWAY_MS
        tries.checked(tries.toCheck(queue)!!, opens = true)
        assertFalse(tries.isBlocked(queue))
        assertEquals(queue[0], tries.next(queue))
    }

    @Test
    fun `a message that just came doesn't wait behind the old ones`() = runBlocking {
        val order = java.util.Collections.synchronizedList(ArrayList<String>())
        signer = { Thread.sleep(20); order += it; "hello" }
        for (n in 1..40) arrive(n)
        arrive(100)
        assertTrue(waitFor { shown() == 41 })
        assertTrue("came as number ${order.indexOf(cipher(100)) + 1}", order.indexOf(cipher(100)) < 12)
    }
}
