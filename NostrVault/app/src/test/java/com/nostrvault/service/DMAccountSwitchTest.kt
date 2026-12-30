package com.nostrvault.service

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.local.CredentialStore
import com.nostrvault.data.model.MessageReaction
import com.nostrvault.relay.AccountBunkerConfig
import com.nostrvault.relay.HavenConfig
import com.nostrvault.relay.VerifiedEvents
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.unmockkAll
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.emptyFlow
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.concurrent.CountDownLatch

/** What is under way when the account changes stays with the account it belongs to, on screen and on disk. */
@OptIn(ExperimentalCoroutinesApi::class)
class DMAccountSwitchTest {
    private val a = "a".repeat(64)
    private val b = "b".repeat(64)
    private val bob = "d".repeat(64)
    private val now = System.currentTimeMillis() / 1000
    private val main = java.util.concurrent.Executors.newSingleThreadExecutor().asCoroutineDispatcher()
    private val active = MutableStateFlow(a)
    private lateinit var dir: File
    private lateinit var service: DMService

    @Before
    fun setUp() {
        // One real thread, as the app's main thread: a switch and the inbox's writes rely on it.
        Dispatchers.setMain(main)
        dir = Files.createTempDirectory("dm-switch").toFile()
        mockkObject(CredentialStore, VerifiedEvents, NIP04Service, NIP17Service, NIP46Service)
        every { CredentialStore.getKeychainPassword(any()) } returns null
        every { CredentialStore.getNsec(any()) } returns null
        every { CredentialStore.getCredentialHexKey(any()) } returns null
        every { VerifiedEvents.verify(any<JsonObject>(), any()) } returns true
        every { NIP46Service.isConnected } returns MutableStateFlow(true)
        every { NIP46Service.connectedPubkey } answers { active.value }
        service = newService(bunker = false)
    }

    private fun newService(bunker: Boolean): DMService {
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
        every { configStore.activeAccountHexPubkey } returns active
        val nostr = mockk<NostrService>(relaxed = true)
        every { nostr.configStore } returns configStore
        every { nostr.activeHexPubkey } answers { active.value }
        every { nostr.relayLists } returns MutableStateFlow(emptyMap())
        every { nostr.dmRelayLists } returns MutableStateFlow(emptyMap())
        return DMService(configStore, CredentialStore, nostr, mockk(relaxed = true), stubFeedService())
            .also { it.signerOpensOurLine = { false } }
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
        return e.encodeToString(ByteArray(16) { (n shr (8 * (it % 4))).toByte() }) + "?iv=" + e.encodeToString(ByteArray(16))
    }

    private fun event(n: Int, kind: Int = 4) = Json.parseToJsonElement(
        """{"id":"${n.toString(16).padStart(64, '0')}","pubkey":"$bob","kind":$kind,"created_at":$now,"content":"${cipher(n)}","tags":[["p","$a"]],"sig":"f"}""",
    ).jsonObject

    private fun message(id: String) =
        DMMessage(id = id, content = "text $id", timestamp = now, senderPubkey = bob, isFromMe = false, isNIP04 = true)

    /** The messages held for the account. The screen's `conversations` follows this list a moment later. */
    private fun shown(s: DMService = service) = s._conversations.value.sumOf { it.messages.size }
    private fun savedIn(account: String) = File(dir, "dm_cache_$account.json").takeIf { it.exists() }
        ?.let { f -> Json.parseToJsonElement(f.readText()).jsonArray.sumOf { it.jsonObject["messages"]!!.jsonArray.size } } ?: 0

    private suspend fun start(s: DMService = service) { withContext(main) { s.startListening() }; s.readMarks.await() }
    private suspend fun switchTo(account: String, s: DMService = service) {
        active.value = account
        withContext(main) { s.switchAccount() }
    }

    /** [arrive] runs until its decrypt has begun, the account changes, and only then the decrypt ends. */
    private suspend fun switchDuring(begun: CountDownLatch, end: CountDownLatch, arrive: suspend () -> Unit) {
        val job = service.scope.launch(Dispatchers.IO) { arrive() }
        withContext(Dispatchers.IO) { begun.await() }
        switchTo(b)
        service.readMarks.await()
        end.countDown()
        job.join()
        service.writeCacheNow()
    }

    @Test
    fun `a message still being opened when the account changes is not the new account's`() = runBlocking {
        val begun = CountDownLatch(1); val end = CountDownLatch(1)
        every { NIP04Service.decrypt(any(), any(), any()) } answers { begun.countDown(); end.await(); "hello" }
        start()
        val generation = service.switchGeneration
        switchDuring(begun, end) { service.handleIncomingNIP04(event(1), generation) }
        assertEquals(0, shown())
        assertEquals(0, savedIn(b))
        assertTrue("nothing to look up either", service.openedMessages.isEmpty())
        assertFalse("still new, should it be the new account's too", event(1).dmId()!! in service.seenGiftWrapIds)
    }

    private fun wrapHolds(kind: Int, begun: CountDownLatch, end: CountDownLatch) =
        every { NIP17Service.unwrapGiftWrappedDM(any(), any(), any()) } answers {
            begun.countDown(); end.await()
            """{"pubkey":"$bob","kind":$kind,"created_at":$now,"content":"+","tags":[["p","$a"],["e","${"1".repeat(64)}"],["k","14"]]}"""
        }

    @Test
    fun `nor is a sealed message, or a reaction`() = runBlocking {
        for (kind in listOf(14, 7)) {
            val begun = CountDownLatch(1); val end = CountDownLatch(1)
            wrapHolds(kind, begun, end)
            active.value = a
            start()
            val generation = service.switchGeneration
            switchDuring(begun, end) { service.handleIncomingGiftWrap(event(kind, 1059), generation) }
            assertEquals(0, shown())
            assertTrue(service.reactions.byRoom.value.isEmpty())
            service.scope.cancel()
            service = newService(bunker = false)
        }
    }

    @Test
    fun `nor one a bunker answers late, and it waits in its own account's queue`() = runBlocking {
        service.scope.cancel()
        service = newService(bunker = true)
        val asked = CompletableDeferred<Unit>(); val answer = CompletableDeferred<Unit>()
        coEvery { NIP46Service.nip04Decrypt(any(), any()) } coAnswers { asked.complete(Unit); answer.await(); "hello" }
        start()
        service.handleIncomingNIP04(event(1), service.switchGeneration)
        asked.await()
        switchTo(b)
        service.readMarks.await()
        answer.complete(Unit)
        withTimeoutOrNull(5_000) { while (service.decryptDrainMutex.isLocked) delay(10) }
        assertEquals(0, shown())
        assertTrue(service.pendingDecryptQueue.isEmpty())
        switchTo(a)
        assertTrue(withTimeoutOrNull(5_000) { while (shown() != 1) delay(10); true } ?: false)
    }

    @Test
    fun `a page being saved during a switch leaves the old inbox whole`() = runBlocking {
        val kept = listOf(DMConversation(id = bob, messages = (1..3000).map { message("keep$it") }))
        repeat(8) { round ->
            active.value = a
            val s = newService(bunker = false)
            s.writeCache(a, kept)
            start(s)
            val generation = s.switchGeneration
            val pages = (1..3).map { p ->
                launch(Dispatchers.IO) {
                    var n = 0
                    while (s.switchGeneration == generation) {
                        s.mergeMessage(bob, message("p$p-${n++}"), generation)
                        s.writePendingQueueNow()
                    }
                }
            }
            delay(20L + 15 * round)
            switchTo(b, s)
            pages.joinAll()
            s.switchSaveJob!!.join()
            assertTrue("round $round: ${savedIn(a)}", savedIn(a) >= 3000)
            // And straight on to B and back: what A's switch saved is what A shows.
            assertEquals(0, shown(s))
            switchTo(a, s)
            s.readMarks.await()
            assertEquals(savedIn(a), shown(s))
            s.scope.cancel()
            dir.listFiles()!!.forEach { it.delete() }
        }
    }

    @Test
    fun `what one save says is on disk is still there after the others`() = runBlocking {
        repeat(40) {
            val s = newService(bunker = true).also { it.loadedCacheKey = a }
            coEvery { NIP46Service.nip04Decrypt(any(), any()) } returns null
            val safe = java.util.Collections.synchronizedSet(HashSet<String>())
            (1..6).map { k ->
                launch(Dispatchers.IO) {
                    repeat(4) { p ->
                        val page = (1..20).map { n -> event(k * 1000 + p * 100 + n) }
                        s.pendingDecryptQueue.addAll(page)
                        if (s.writePendingQueueNow()) page.forEach { e -> safe += e.dmId()!! }
                    }
                }
            }.joinAll()
            val held = Json.parseToJsonElement(File(dir, "dm_pending_$a.json").readText()).jsonArray.map { (it as JsonObject).dmId() }
            assertEquals(480, safe.size)
            assertTrue(held.containsAll(safe))
            s.scope.cancel()
        }
    }

    @Test
    fun `an unreadable signer queue has the relays read again`() = runBlocking {
        val url = "wss://relay.example"
        service.writeCache(a, listOf(DMConversation(id = bob, messages = listOf(message("1")))))
        val file = File(dir, DMReadMarks.fileName(a))
        DMReadMarks(file).run { readUpTo(url, now); DMStream.entries.forEach { finished(url, it) } }
        assertTrue(DMReadMarks(file).isDone(url))
        File(dir, "dm_pending_$a.json").writeText("""[{"id":"1","ki""")
        start()
        assertFalse(service.readMarks.await().isDone(url))
        assertFalse(DMReadMarks(file).isDone(url))
        assertEquals("the inbox itself is fine", 1, shown())
        assertEquals(listOf("""[{"id":"1","ki"""), setAside("dm_pending_$a").map { it.readText() })
    }

    private fun setAside(name: String) = dir.listFiles()!!.filter { it.name.startsWith("$name.json.unreadable-") }

    @Test
    fun `saved chats and reactions that can't be read are kept, and what comes is saved beside them`() = runBlocking {
        val url = "wss://relay.example"
        val marks = File(dir, DMReadMarks.fileName(a))
        DMReadMarks(marks).run { readUpTo(url, now); DMStream.entries.forEach { finished(url, it) } }
        File(dir, "dm_cache_$a.json").writeText("[{ half a fi")
        File(dir, DMReactionStore.fileName(a)).writeText("{ half")
        start()
        assertFalse("read again", service.readMarks.await().isDone(url))
        withContext(main) { service._conversations.value = listOf(DMConversation(id = bob, messages = listOf(message("1")))) }
        assertTrue(service.writeCacheNow())
        assertEquals(1, savedIn(a))
        assertEquals(listOf("[{ half a fi"), setAside("dm_cache_$a").map { it.readText() })
        assertEquals(listOf("{ half"), setAside("dm_reactions_$a").map { it.readText() })
    }

    @Test
    fun `reactions that can't be read have the relays read again`() = runBlocking {
        val url = "wss://relay.example"
        service.writeCache(a, listOf(DMConversation(id = bob, messages = listOf(message("1")))))
        val file = File(dir, DMReadMarks.fileName(a))
        DMReadMarks(file).run { readUpTo(url, now); DMStream.entries.forEach { finished(url, it) } }
        File(dir, DMReactionStore.fileName(a)).writeText("{ half")
        start()
        assertFalse(service.readMarks.await().isDone(url))
    }

    @Test
    fun `saved chats that can't even be set aside are not replaced`() = runBlocking {
        val file = File(dir, "dm_cache_$a.json").apply { writeText("[{ half a fi") }
        assertTrue(dir.setWritable(false))
        start()
        assertTrue(dir.setWritable(true))
        withContext(main) { service._conversations.value = listOf(DMConversation(id = bob, messages = listOf(message("1")))) }
        assertFalse(service.writeCacheNow())
        assertEquals("[{ half a fi", file.readText())
        assertEquals("still shown", 1, shown())
    }

    @Test
    fun `a reaction that comes before its account's file is read is added to it`() = runBlocking {
        val store = DMReactionStore(service.scope)
        fun reaction(n: Int) = MessageReaction("$n", "m$n", bob, "+", null, now + n)
        val fileA = File(dir, DMReactionStore.fileName(a)); val fileB = File(dir, DMReactionStore.fileName(b))
        store.load(fileA)
        store.add(bob, reaction(1))
        // Straight to B and back, before anything had to be written.
        store.close()
        assertTrue(store.byRoom.value.isEmpty())
        store.load(fileB)
        assertTrue(store.byRoom.value.isEmpty())
        store.close()
        store.add(bob, reaction(2))
        assertFalse(store.add(bob, reaction(3)) { false })
        store.load(fileA)
        assertEquals(listOf("1", "2"), store.byRoom.value.getValue(bob).map { it.id }.sorted())
        assertTrue(withTimeoutOrNull(5_000) { while (!fileA.exists() || "\"2\"" !in fileA.readText()) delay(10); true } ?: false)
        assertFalse(fileB.exists())
    }
}
