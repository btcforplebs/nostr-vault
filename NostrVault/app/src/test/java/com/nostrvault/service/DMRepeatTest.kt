package com.nostrvault.service

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.local.CredentialStore
import com.nostrvault.relay.AccountBunkerConfig
import com.nostrvault.relay.HavenConfig
import com.nostrvault.relay.VerifiedEvents
import com.nostrvault.util.NostrEventId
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
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.concurrent.atomic.AtomicInteger

/**
 * One message can come in many gift wraps (one per relay, or sent again when a relay was slow). It is one
 * message: one bubble, one unread, one alert. Known by the id the app works out, never by its words or a claimed id.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class DMRepeatTest {
    private val me = "a".repeat(64)
    private val bob = "b".repeat(64)
    private val now = System.currentTimeMillis() / 1000
    private val main = java.util.concurrent.Executors.newSingleThreadExecutor().asCoroutineDispatcher()
    private lateinit var dir: File
    private lateinit var service: DMService
    private var bunker = false
    /** What is in each wrap, by the wrap's content. */
    private val inside = java.util.concurrent.ConcurrentHashMap<String, String>()
    private val opened = AtomicInteger()
    private var wraps = 0

    @Before
    fun setUp() {
        // One real thread, as the app's main thread: the inbox's writes rely on it.
        Dispatchers.setMain(main)
        dir = Files.createTempDirectory("dm-repeat").toFile()
        mockkObject(CredentialStore, VerifiedEvents, NIP17Service, NIP46Service)
        every { CredentialStore.getKeychainPassword(any()) } returns null
        every { CredentialStore.getNsec(any()) } returns null
        every { CredentialStore.getCredentialHexKey(any()) } returns null
        every { VerifiedEvents.verify(any<JsonObject>(), any()) } returns true
        every { NIP17Service.unwrapGiftWrappedDM(any(), any(), any()) } answers { opened.incrementAndGet(); inside[firstArg()] }
        every { NIP46Service.isConnected } returns MutableStateFlow(true)
        every { NIP46Service.connectedPubkey } returns me
        // A bunker opens the wrap, then the seal in it.
        coEvery { NIP46Service.nip44Decrypt(any(), any()) } answers {
            val content = secondArg<String>()
            if (content.startsWith("seal ")) inside[content.removePrefix("seal ")]
            else { opened.incrementAndGet(); """{"pubkey":"$bob","kind":13,"content":"seal $content"}""" }
        }
        service = newService()
    }

    private fun newService(): DMService {
        val npub = "npub1owner"
        val config = MutableStateFlow(
            HavenConfig(
                ownerNpub = npub, ownerHexKey = if (bunker) null else "c".repeat(64), relayPort = 1,
                appSupportDir = dir.absolutePath, dmRelays = emptyList(),
                accountSigningModes = if (bunker) mapOf(npub to "nip46") else emptyMap(),
                accountBunkerConfigs = if (!bunker) emptyMap() else mapOf(
                    npub to AccountBunkerConfig("bunker://${"d".repeat(64)}?relay=wss://relay.invalid", "d".repeat(64), "e".repeat(64)),
                ),
            ),
        )
        val configStore = mockk<ConfigStore>(relaxed = true)
        every { configStore.config } returns config
        every { configStore.accountSwitches } returns emptyFlow()
        every { configStore.activeAccountHexPubkey } returns MutableStateFlow(me)
        val nostr = mockk<NostrService>(relaxed = true)
        every { nostr.configStore } returns configStore
        every { nostr.activeHexPubkey } returns me
        every { nostr.relayLists } returns MutableStateFlow(emptyMap())
        every { nostr.dmRelayLists } returns MutableStateFlow(emptyMap())
        every { nostr.profiles } returns MutableStateFlow(mapOf(bob to mockk(relaxed = true) { every { pictureURL } returns null }))
        return DMService(configStore, CredentialStore, nostr, mockk(relaxed = true), stubFeedService())
    }

    @After
    fun tearDown() {
        service.scope.cancel()
        InAppBannerBus.onShow = null
        InAppBannerBus.onEnd = null
        unmockkAll()
        Dispatchers.resetMain()
        main.close()
        dir.deleteRecursively()
    }

    private suspend fun start() { withContext(main) { service.startListening() }; service.readMarks.await() }
    private suspend fun restart() {
        assertTrue(service.writeCacheNow())
        service.scope.cancel()
        service = newService()
        start()
    }

    private fun rumor(text: String, at: Long = now, from: String = bob, kind: Int = 14, tags: String = "", claims: String = "") =
        """{${if (claims.isEmpty()) "" else "\"id\":\"$claims\","}"pubkey":"$from","kind":$kind,"created_at":$at,"content":"$text","tags":[["p","${if (from == me) bob else me}"]$tags]}"""

    /** A new wrap with [rumor] in it, dated [at] as a relay would serve it. */
    private fun wrap(rumor: String, at: Long = now): JsonObject {
        val n = ++wraps
        val content = java.util.Base64.getEncoder().encodeToString(ByteArray(120) { if (it == 0) 2 else if (it == 1) n.toByte() else 7 })
        inside[content] = rumor
        return Json.parseToJsonElement(
            """{"id":"${n.toString(16).padStart(64, '0')}","pubkey":"${"9".repeat(64)}","kind":1059,"created_at":$at,"content":"$content","tags":[["p","$me"]],"sig":"f"}""",
        ).jsonObject
    }

    private suspend fun arrive(vararg events: JsonObject) = events.forEach { service.handleIncomingGiftWrap(it, service.switchGeneration) }
    private val shown get() = service._conversations.value.flatMap { it.messages }
    private val unread get() = service._conversations.value.sumOf { it.unreadCount }
    private suspend fun waitFor(check: () -> Boolean) = withTimeoutOrNull(5_000) { while (!check()) delay(10); true } ?: false

    @Test
    fun `a wrap for each of 17 relays is one message and one unread`() = runBlocking {
        start()
        // A sender may claim any id: it isn't looked at.
        repeat(17) { arrive(wrap(rumor("hi", claims = "$it".padStart(64, '0')))) }
        assertEquals("bubbles, unread", listOf(1, 1), listOf(shown.size, unread))
    }

    @Test
    fun `a read chat stays read when an old page or a new wrap brings the message again`() = runBlocking {
        start()
        arrive(wrap(rumor("one", now - 60)), wrap(rumor("two")))
        withContext(main) { service.markRead(bob) }
        arrive(wrap(rumor("one", now - 60), now - 86_400), wrap(rumor("two")))
        assertEquals("bubbles, unread", listOf(2, 0), listOf(shown.size, unread))
        assertEquals(listOf("one", "two"), shown.map { it.content })
    }

    @Test
    fun `the same words, or the same claimed id, are still two messages`() = runBlocking {
        start()
        val claimed = "f".repeat(64)
        arrive(wrap(rumor("ok", now - 1, claims = claimed)), wrap(rumor("ok", claims = claimed)), wrap(rumor("fine", claims = claimed)))
        assertEquals("bubbles, unread", listOf(3, 3), listOf(shown.size, unread))
    }

    @Test
    fun `your own second message in the same second is shown while it is sent`() = runBlocking {
        start()
        val id = NostrEventId.of(Json.parseToJsonElement(rumor("ok", from = me)).jsonObject)
        fun sending(n: Int) = DMMessage(id = "u$n", content = "ok", timestamp = now, senderPubkey = me, isFromMe = true, sendState = DMSendState.SENDING, rumorId = id)
        withContext(main) { service.addMessageToConversation(bob, sending(1)); service.addMessageToConversation(bob, sending(2)) }
        assertEquals(2, shown.size)
    }

    @Test
    fun `after a restart a repeat is still one, and its wrap is not opened again`() = runBlocking {
        start()
        val copies = Array(3) { wrap(rumor("hi")) }
        arrive(*copies)
        withContext(main) { service.markRead(bob) }
        restart()
        val before = opened.get()
        // The phone's own relay sends all it has at every start.
        arrive(*copies)
        val again = opened.get() - before
        arrive(wrap(rumor("hi")))
        assertEquals("bubbles, unread, opened again", listOf(1, 0, 0), listOf(shown.size, unread, again))
    }

    /** Copies as an older build saved them: each its own bubble, by its wrap's id. */
    private fun copies(text: String, wraps: List<String>, at: Long = now) = wraps.map {
        DMMessage(id = it, content = text, timestamp = at, senderPubkey = bob, isFromMe = false, rumorId = idOf(rumor(text, at)))
    }
    private fun idOf(rumor: String) = NostrEventId.of(Json.parseToJsonElement(rumor).jsonObject)
    private fun save(unread: Int, vararg messages: DMMessage) = service.writeCache(me, listOf(DMConversation(id = bob, messages = messages.toList(), unreadCount = unread)))
    private val file get() = File(dir, "dm_cache_$me.json")
    private fun inFile() = Json.decodeFromString<List<DMConversation>>(file.readText()).flatMap { it.messages }

    @Test
    fun `copies already saved become one, and none comes back`() = runBlocking {
        val wraps = Array(4) { wrap(rumor("hi")) }
        save(5, *copies("hi", wraps.map { it.dmId()!! }).toTypedArray(), *copies("bye", listOf("z")).toTypedArray())
        File(dir, DMReactionStore.fileName(me)).writeText("""{"$bob":[{"id":"${"5".repeat(64)}","target":"${idOf(rumor("hi"))}","pubkey":"$me","content":"+","createdAt":$now}]}""")
        start()
        assertEquals(listOf("hi", "bye"), shown.map { it.content })
        assertEquals("unread, reactions", listOf(2, 1), listOf(unread, reactions))
        repeat(2) {
            arrive(*wraps)
            assertEquals("bubbles, unread, opened again", listOf(2, 2, 0), listOf(shown.size, unread, opened.get()))
            restart()
            assertEquals("in the file", 2, inFile().size)
        }
        assertEquals("alerts", 0, alerts(first = false, wraps.toList()))
        arrive(wrap(rumor("hi")))
        assertEquals("bubbles, unread", listOf(2, 2), listOf(shown.size, unread))
    }

    @Test
    fun `more copies than are remembered as they come are all known`() = runBlocking {
        val wraps = Array(120) { wrap(rumor("hi")) }
        save(0, *copies("hi", wraps.map { it.dmId()!! }).toTypedArray())
        start()
        arrive(*wraps)
        assertEquals("bubbles, unread, opened", listOf(1, 0, 0), listOf(shown.size, unread, opened.get()))
        arrive(wrap(rumor("hi")))
        assertEquals("bubbles, unread, wraps known", listOf(1, 0, 119), listOf(shown.size, unread, shown.single().otherWraps.size))
    }

    @Test
    fun `what was read stays read, what wasn't stays unread`() {
        fun unreadOf(unread: Int, vararg messages: DMMessage) = DMRepeat.withoutSavedCopies(DMConversation(bob, messages.toList(), unread)).unreadCount
        val a = copies("a", listOf("1", "2", "3"), now - 9).toTypedArray()
        val n = copies("n", listOf("4"), now).toTypedArray()
        assertEquals("read", 0, unreadOf(0, *a, *n))
        assertEquals("a late copy of a read one", 0, unreadOf(2, *a))
        assertEquals("only the new one", 1, unreadOf(1, *a, *n))
        assertEquals("all new", 2, unreadOf(4, *a, *n))
        assertEquals("new, after a read one with a late copy", 1, unreadOf(2, *a, *n))
        val late = copies("late", listOf("0"), now - 99).toTypedArray()
        assertEquals("the late one may be it", 1, unreadOf(1, *late, *a))
        assertEquals("even with every copy counted", 1, unreadOf(2, *late, *a))
        val b = copies("b", listOf("5", "6"), now - 5).toTypedArray()
        assertEquals("both were read", 0, unreadOf(1, *a, *b))
        assertEquals("b may be new", 1, unreadOf(2, *b.map { it.copy(timestamp = now - 20, rumorId = "e".repeat(64)) }.toTypedArray(), *a))
        val mine = DMMessage(id = "m", content = "m", timestamp = now, senderPubkey = me, isFromMe = true)
        assertEquals("yours don't count", 1, unreadOf(1, *a, *n, mine))
    }

    @Test
    fun `everything without a certain id, and what you sent from here, is left alone`() {
        val one = copies("hi", listOf("1", "2")).toTypedArray()
        val mine = one.map { it.copy(senderPubkey = me, isFromMe = true) }
        fun same(why: String, vararg messages: DMMessage) =
            DMConversation(bob, messages.toList(), 1).let { assertTrue(why, DMRepeat.withoutSavedCopies(it) === it) }
        same("no id", *one.map { it.copy(rumorId = null) }.toTypedArray())
        same("not an id", *one.map { it.copy(rumorId = "abc") }.toTypedArray())
        same("kind 4", *one.map { it.copy(isNIP04 = true) }.toTypedArray())
        same("another writer", one[0], one[1].copy(senderPubkey = me))
        same("the same words, two messages", one[0], copies("hi", listOf("2"), now + 1)[0])
        for (state in DMSendState.entries) same("$state", mine[0], mine[1].copy(sendState = state))
        same("sent twice from here", mine[0].copy(selfWrapId = "s1"), mine[1].copy(selfWrapId = "s2"))
        val sent = DMRepeat.withoutSavedCopies(DMConversation(bob, listOf(mine[0], mine[1].copy(selfWrapId = "s")))).messages.single()
        assertEquals("the one sent from here stays", listOf("2", "s", listOf("1")), listOf(sent.id, sent.selfWrapId, sent.otherWraps))
    }

    @Test
    fun `the same message in two chats stays in both`() = runBlocking {
        val room = "$bob,${"c".repeat(64)}"
        val (x, y) = copies("hi", listOf("x", "y"))
        service.writeCache(me, listOf(DMConversation(bob, listOf(x)), DMConversation(room, listOf(y))))
        start()
        assertEquals(listOf("x", "y"), shown.map { it.id })
    }

    @Test
    fun `a save that fails, or a kill before it, leaves the old file whole`() = runBlocking {
        save(0, *copies("hi", listOf("x", "y")).toTypedArray(), *copies("bye", listOf("z")).toTypedArray())
        val before = file.readText()
        // Nothing can be written: where the new file is put together is taken.
        val tmp = File(dir, file.name + ".tmp").apply { mkdir(); File(this, "x").writeText("") }
        start()
        assertEquals(listOf("hi", "bye"), shown.map { it.content })
        assertEquals("not saved", false, service.writeCacheNow())
        assertEquals(before, file.readText())
        // Killed here; the next start does it again, and this time it can be saved.
        service.scope.cancel()
        tmp.deleteRecursively()
        // A half-written new file from a kill in the middle of a save is never read.
        tmp.writeText("[{\"id\":")
        service = newService()
        start()
        assertEquals(before, file.readText())
        assertTrue(waitFor { inFile().size == 2 })
        assertEquals(listOf("hi", "bye"), inFile().map { it.content })
    }

    @Test
    fun `copies a signer opens later are one message`() = runBlocking {
        service.scope.cancel()
        bunker = true
        service = newService()
        start()
        arrive(*Array(5) { wrap(rumor("hi")) })
        assertTrue(waitFor { service.pendingDecryptQueue.isEmpty() && shown.isNotEmpty() && !service.decryptDrainMutex.isLocked })
        assertEquals("bubbles, unread", listOf(1, 1), listOf(shown.size, unread))
    }

    private val target = "1".repeat(64)
    private fun reaction(at: Long = now) = rumor("+", at, kind = 7, tags = """,["e","$target"],["k","14"]""")
    private fun takenBack(reaction: String) =
        rumor("", kind = 5, tags = """,["e","${NostrEventId.of(Json.parseToJsonElement(reaction).jsonObject)}"],["k","7"]""")
    private val reactions get() = service.reactions.byRoom.value[bob].orEmpty().size

    @Test
    fun `a reaction in several wraps is one`() = runBlocking {
        start()
        arrive(*Array(4) { wrap(reaction()) })
        assertEquals(1, reactions)
        assertEquals("bubbles, unread", listOf(0, 0), listOf(shown.size, unread))
    }

    @Test
    fun `a reaction taken back does not return in another wrap, a new one does show`() = runBlocking {
        start()
        val r = reaction()
        arrive(wrap(r), wrap(takenBack(r)), wrap(r))
        assertEquals(0, reactions)
        arrive(wrap(reaction(now + 5)))
        assertEquals(1, reactions)
    }

    /** The alerts shown when the relay's marker for each wrap comes [first] or after the wrap was opened. */
    private suspend fun alerts(first: Boolean, copies: List<JsonObject>, noMarkerFor: Set<Int> = emptySet()): Int {
        val shown = AtomicInteger()
        val alerts = LocalNotificationService(
            mockk(relaxed = true), service.configStore, { service.nostrService }, { mockk(relaxed = true) }, { service },
            { mockk(relaxed = true) }, { mockk(relaxed = true) },
        )
        alerts.appInForeground = true
        InAppBannerBus.onShow = { shown.incrementAndGet() }
        InAppBannerBus.onEnd = null
        val announce = LocalNotificationService::class.java.declaredMethods.single { it.name == "announceDm" }.apply { isAccessible = true }
        copies.forEachIndexed { i, copy ->
            fun marker() { if (i !in noMarkerFor) announce.invoke(alerts, copy.dmId(), "giftwrap", "", me, "npub1owner", emptySet<String>()) }
            if (first) marker()
            arrive(copy)
            if (!first) marker()
        }
        delay(300)
        return shown.get()
    }

    /** You wrote Bob before, so his messages aren't requests. */
    private suspend fun startWithBob() {
        service.writeCache(me, listOf(DMConversation(id = bob, messages = listOf(DMMessage(id = "mine", content = "hello", timestamp = now - 900, senderPubkey = me, isFromMe = true)))))
        start()
    }

    @Test
    fun `four wraps alert once, in either order, and a new message alerts`() = runBlocking {
        startWithBob()
        assertEquals("marker first", 1, alerts(first = true, List(4) { wrap(rumor("a")) }))
        assertEquals("opened first", 1, alerts(first = false, List(4) { wrap(rumor("b")) }))
        assertEquals("two messages", 2, alerts(first = false, listOf(wrap(rumor("c")), wrap(rumor("c", now - 1)))))
    }

    @Test
    fun `when only a later wrap may alert, the message still does`() = runBlocking {
        startWithBob()
        // The relay leaves out wraps dated too far back, and each copy has its own date.
        assertEquals(1, alerts(first = false, List(3) { wrap(rumor("a")) }, noMarkerFor = setOf(0)))
    }

    @Test
    fun `a message known from before a restart, or read since, does not alert again`() = runBlocking {
        startWithBob()
        arrive(wrap(rumor("a")))
        restart()
        assertEquals("after a restart", 0, alerts(first = false, List(3) { wrap(rumor("a")) }))
        arrive(wrap(rumor("b")))
        withContext(main) { service.markRead(bob) }
        assertEquals("read", 0, alerts(first = false, List(3) { wrap(rumor("b")) }))
    }
}
