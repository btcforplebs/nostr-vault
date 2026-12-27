package com.nostrvault.service

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.local.CredentialStore
import com.nostrvault.data.remote.RelayConnection
import com.nostrvault.data.remote.WebSocketClient.ConnectionState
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
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.emptyFlow
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files

/** No message goes missing because it is old, because a relay caps its answers, or because it didn't answer once. */
@OptIn(ExperimentalCoroutinesApi::class)
class DMLookBackTest {
    private val me = "a".repeat(64)
    private val bob = "b".repeat(64)
    private val url = "wss://relay.example"
    private val now = System.currentTimeMillis() / 1000
    private val day = 24 * 60 * 60L
    private val main = java.util.concurrent.Executors.newSingleThreadExecutor().asCoroutineDispatcher()
    private lateinit var dir: File
    private lateinit var service: DMService
    private val relay = FakeRelay()

    /** Serves [events] newest first, at most [cap] per REQ, as relays do. */
    private class FakeRelay(val cap: Int = 500) {
        var events: List<JsonObject> = emptyList()
        /** What REQ number n gets: "" to answer it, "silent", "cut" (half a page, no EOSE), or a CLOSED reason. */
        var answer: (Int) -> String = { "" }
        /** Sent as live messages in the middle of REQ number n's page, before its EOSE. */
        var midPage: (Int) -> List<JsonObject> = { emptyList() }
        /** The connection opens this long after it is dialled. What is sent before that is lost. */
        var opensAfterMs = 0L
        val sentTooEarly = java.util.concurrent.atomic.AtomicInteger()
        val asked = java.util.Collections.synchronizedList(ArrayList<JsonObject>())

        fun dial() = object : RelayConnection {
            override val messages = MutableSharedFlow<String>(extraBufferCapacity = 100_000)
            override val connectionState = MutableStateFlow(ConnectionState.DISCONNECTED)
            override fun connect() {
                if (opensAfterMs == 0L) connectionState.value = ConnectionState.CONNECTED
                else Thread { Thread.sleep(opensAfterMs); connectionState.value = ConnectionState.CONNECTED }.start()
            }
            override fun disconnect() { connectionState.value = ConnectionState.DISCONNECTED }
            override fun send(message: String): Boolean {
                if (connectionState.value != ConnectionState.CONNECTED) { sentTooEarly.incrementAndGet(); return false }
                val frame = Json.parseToJsonElement(message).jsonArray
                if (frame[0].jsonPrimitive.content != "REQ") return true
                val id = frame[1].jsonPrimitive.content
                val f = frame[2].jsonObject
                val n = synchronized(asked) { asked.add(f); asked.size }
                var cut = false
                when (val how = answer(n)) {
                    "" -> Unit
                    "silent" -> return true
                    "cut" -> cut = true
                    else -> { messages.tryEmit("""["CLOSED","$id","$how"]"""); return true }
                }
                fun num(k: String) = f[k]?.jsonPrimitive?.long
                val kind = f["kinds"]!!.jsonArray[0].jsonPrimitive.content
                events.filter { e ->
                    val t = e["created_at"]!!.jsonPrimitive.long
                    e["kind"]!!.jsonPrimitive.content == kind && "authors" !in f &&
                        t >= (num("since") ?: 0) && t <= (num("until") ?: Long.MAX_VALUE)
                }.sortedByDescending { it["created_at"]!!.jsonPrimitive.long }.take(cap)
                    .let { page -> if (cut) page.take(page.size / 2) else page.dropLast(1) + (if (kind == "4" && "authors" !in f) midPage(n) else emptyList()) + page.takeLast(1) }
                    .forEach { messages.tryEmit("""["EVENT","$id",$it]""") }
                if (!cut) messages.tryEmit("""["EOSE","$id"]""")
                return true
            }
        }
    }

    private fun note(n: Int, at: Long) = Json.parseToJsonElement(
        """{"id":"${n.toString(16).padStart(64, '0')}","pubkey":"$bob","kind":4,"created_at":$at,"content":"m$n","tags":[["p","$me"]],"sig":"f"}""",
    ).jsonObject

    @Before
    fun setUp() {
        // One real thread, as the app's main thread: the inbox's writes rely on it.
        Dispatchers.setMain(main)
        dir = Files.createTempDirectory("dm-look-back").toFile()
        mockkObject(CredentialStore, VerifiedEvents, NIP04Service)
        every { CredentialStore.getKeychainPassword(any()) } returns null
        every { CredentialStore.getNsec(any()) } returns null
        every { CredentialStore.getCredentialHexKey(any()) } returns null
        every { VerifiedEvents.verify(any<JsonObject>(), any()) } returns true
        every { NIP04Service.decrypt(any(), any(), any()) } answers { firstArg() }
        service = newService()
    }

    private fun newService(): DMService {
        val config = MutableStateFlow(
            HavenConfig(ownerNpub = "npub1owner", ownerHexKey = "c".repeat(64), appSupportDir = dir.absolutePath, dmRelays = emptyList()),
        )
        val configStore = mockk<ConfigStore>(relaxed = true)
        every { configStore.config } returns config
        every { configStore.accountSwitches } returns emptyFlow()
        every { configStore.activeAccountHexPubkey } returns MutableStateFlow(me)
        val nostr = mockk<NostrService>(relaxed = true)
        every { nostr.configStore } returns configStore
        every { nostr.activeHexPubkey } returns me
        every { nostr.relayLists } returns MutableStateFlow(emptyMap())
        every { nostr.dmRelayLists } returns MutableStateFlow(mapOf(me to listOf(url)))
        coEvery { nostr.fetchNewestReplaceable(any(), any(), any(), any()) } returns null
        return DMService(configStore, CredentialStore, nostr, mockk(relaxed = true), stubFeedService()).also {
            // The default lists' relays have nothing.
            it.dialDmRelay = { to, _ -> if (to == url) relay.dial() else FakeRelay().dial() }
        }
    }

    @After
    fun tearDown() {
        service.scope.cancel()
        unmockkAll()
        Dispatchers.resetMain()
        main.close()
        dir.deleteRecursively()
    }

    /** The app opens: the saved inbox loads, then one read of the relay. */
    private suspend fun open(s: DMService = service) {
        s.loadCachedConversations(s.switchGeneration)
        s.fetchFromExternalRelays()
    }

    private fun texts(s: DMService = service) = s.conversations.value.flatMap { it.messages }.map { it.content }.toSet()
    private suspend fun marks(s: DMService = service) = s.readMarks.await()

    private suspend fun waitFor(timeoutMs: Long = 20_000, check: suspend () -> Boolean) =
        withTimeoutOrNull(timeoutMs) { while (!check()) delay(20); true } ?: false

    @Test
    fun `a three year old message and more than one page all arrive`() = runBlocking {
        relay.events = (1..1_200).map { note(it, now - 1_000 * day + it * 60) } + note(5_000, now - 60)
        open()
        assertTrue("still ${texts().size} of 1201", waitFor { marks().isDone(url) })
        assertEquals(1_201, texts().size)
    }

    @Test
    fun `a relay that takes a while to open is asked only once it is open`() = runBlocking {
        relay.opensAfterMs = 700
        relay.events = listOf(note(1, now - 40 * day), note(2, now - 60))
        open()
        assertTrue(waitFor { marks().isDone(url) })
        assertEquals(setOf("m1", "m2"), texts())
        assertEquals(0, relay.sentTooEarly.get())
    }

    @Test
    fun `messages of one second that a page cuts through are all kept`() = runBlocking {
        val second = now - 30 * day
        relay.events = (1..450).map { note(it, now - 20 * day + it) } + (451..700).map { note(it, second) }
        open()
        assertTrue(waitFor { marks().isDone(url) })
        assertEquals(700, texts().size)
    }

    @Test
    fun `old messages are history, not unread, and a new one is unread`() = runBlocking {
        relay.events = (1..5).map { note(it, now - 40 * day + it) } + note(6, now - 60)
        open()
        assertTrue(waitFor { marks().isDone(url) })
        assertEquals(1, service.conversations.value.single().unreadCount)
    }

    @Test
    fun `a relay that refuses is not done, and the next pass goes on where it stopped`() = runBlocking {
        relay.events = (1..1_200).map { note(it, now - 300 * day + it * 60) }
        // Three reads of what's new, one page of the look back, then no.
        relay.answer = { n -> if (n >= 5) "error: slow down" else "" }
        open()
        assertTrue(waitFor { relay.asked.size >= 5 && service.relaysLookedBack.isEmpty() && service.relaysBeingRead.isEmpty() })
        assertFalse(marks().isDone(url))
        assertEquals(500, texts().size)

        // The app is closed and opened again; the relay answers now.
        service.scope.cancel()
        relay.answer = { "" }
        relay.asked.clear()
        val next = newService()
        open(next)
        assertTrue(waitFor { marks(next).isDone(url) })
        assertEquals(1_200, texts(next).size)
        assertTrue("it began again from the newest", relay.asked.none { "since" !in it && "until" !in it && "#p" in it && it["kinds"].toString() == "[4]" })
        next.scope.cancel()
    }

    @Test
    fun `once read in full, only new messages are asked for, back to the last complete read`() = runBlocking {
        relay.events = listOf(note(1, now - 60 * day))
        open()
        assertTrue(waitFor { marks().isDone(url) })
        service.scope.cancel()

        // Closed for three weeks: the read starts at the last complete one, not a week back.
        val file = File(dir, DMReadMarks.fileName(me))
        val was = DMReadMarks(file)
        was.readUpTo(url, now - 21 * day)
        relay.events = relay.events + note(2, now - 15 * day)
        relay.asked.clear()
        val next = newService()
        open(next)
        assertTrue(waitFor { "m2" in texts(next) })
        assertTrue(relay.asked.all { "since" in it })
        next.scope.cancel()
    }

    @Test
    fun `without its saved inbox the look back starts over`() = runBlocking {
        relay.events = listOf(note(1, now - 60 * day))
        open()
        assertTrue(waitFor { marks().isDone(url) })
        service.scope.cancel()
        File(dir, "dm_cache_$me.json").writeText("[{ half a fi")
        val next = newService()
        open(next)
        assertTrue(waitFor { texts(next) == setOf("m1") })
        next.scope.cancel()
    }

    @Test
    fun `a message that comes while the saved inbox is being read is kept beside it`() = runBlocking {
        relay.events = listOf(note(1, now - 60 * day))
        open()
        assertTrue(waitFor { marks().isDone(url) })
        service.scope.cancel()
        val next = newService()
        next.loadCachedConversations(next.switchGeneration)
        next.handleIncomingNIP04(note(2, now), next.switchGeneration)
        next.readMarks.await()
        assertEquals(setOf("m1", "m2"), texts(next))
        next.scope.cancel()
    }

    @Test
    fun `live messages with an old date in the middle of a page don't make the next one skip`() = runBlocking {
        relay.events = (1..2_000).map { note(it, now - 300 * day + it * 60) }
        relay.midPage = { n -> if (n > 7) emptyList() else (1..3).map { note(10_000 + n * 10 + it, now - 300 * day + 60 + it) } }
        open()
        assertTrue(waitFor { marks().isDone(url) })
        val missing = (1..2_000).count { "m$it" !in texts() }
        assertEquals(0, missing)
    }

    @Test
    fun `half an answer is not a full read, and all of it comes the next time`() = runBlocking {
        relay.events = (1..800).map { note(it, now - 300 * day + it * 60) } + note(900, now - 60)
        // The new ones come; the look back's first page stops halfway.
        relay.answer = { n -> if (n >= 4) "cut" else "" }
        open()
        assertTrue(waitFor(40_000) { relay.asked.size >= 4 && service.relaysLookedBack.isEmpty() && service.relaysBeingRead.isEmpty() })
        assertFalse(marks().isDone(url))
        assertEquals(com.nostrvault.data.model.ChatOlder.UNANSWERED, service.olderMessages.value)
        relay.answer = { "" }
        service.fetchFromExternalRelays()
        assertTrue(waitFor { marks().isDone(url) })
        assertEquals(801, texts().size)
    }

    @Test
    fun `a message from someone you answered in another app is in Messages, though it came before your answer did`() = runBlocking {
        val theirs = note(1, now - 90 * day)
        service.loadCachedConversations(service.switchGeneration)
        service.readMarks.await()
        service.handleIncomingNIP04(theirs, service.switchGeneration)
        assertTrue(waitFor { texts() == setOf("m1") })
        val split = { service.splitInbox(service.conversations.value, emptySet()) }
        assertEquals("a stranger until you answer", 1, split().requests.size)
        val mine = Json.parseToJsonElement(
            """{"id":"${"9".repeat(64)}","pubkey":"$me","kind":4,"created_at":${now - 89 * day},"content":"mine","tags":[["p","$bob"]],"sig":"f"}""",
        ).jsonObject
        service.handleIncomingNIP04(mine, service.switchGeneration)
        assertTrue(waitFor { "mine" in texts() })
        assertEquals(setOf("m1", "mine"), split().inbox.flatMap { it.messages }.map { it.content }.toSet())
    }
}
