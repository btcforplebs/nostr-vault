package com.nostrvault.service.dmrelays

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.local.CredentialStore
import com.nostrvault.data.local.ProfileRepository
import com.nostrvault.data.model.DMRoom
import com.nostrvault.data.remote.LookupSocketPool
import com.nostrvault.data.remote.WebSocketClient
import com.nostrvault.relay.HavenBridge
import com.nostrvault.relay.HavenConfig
import com.nostrvault.relay.VerifiedEvents
import com.nostrvault.service.*
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.unmockkObject
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.emptyFlow
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicInteger

/**
 * Messages go to a contact's newest message relays (issue 4529). The app's own send, lookup and save code against relays
 * on this machine ([LocalRelays]), with throwaway keys that really sign the relay lists ([TestNostrKey]). Only the
 * sealing is a stand-in: it hands out a numbered wrap, so a second one would show.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class DMRelayRefreshTest {
    private val now = System.currentTimeMillis() / 1000
    private val day = 24 * 3_600L
    private val me = "a".repeat(64)
    private val other = "b".repeat(64)
    private val contact = TestNostrKey()
    private val them = contact.pubkey

    private val readRelay = "wss://read.example"
    private val index = "wss://purplepag.es"
    private val old1 = "wss://old-one.example"
    private val old2 = "wss://old-two.example"
    private val new1 = "wss://new-one.example"
    private val new2 = "wss://new-two.example"

    private val relays = LocalRelays()
    private lateinit var dir: File
    private lateinit var service: DMService
    private lateinit var nostr: NostrService
    private lateinit var scope: CoroutineScope
    @Volatile private var active = me

    /** Every wrap made: its id and who it is for. */
    private val wraps = CopyOnWriteArrayList<Pair<String, String>>()
    private val signed = AtomicInteger()

    @Before
    fun setUp() {
        Dispatchers.setMain(UnconfinedTestDispatcher())
        VerifiedEvents.clearForTest()
        dir = Files.createTempDirectory("dm-relays").toFile()
        ProfileRepository.init(dir)
        mockkObject(CredentialStore)
        every { CredentialStore.getKeychainPassword(any()) } returns null
        every { CredentialStore.getNsec(any()) } returns null
        every { CredentialStore.getCredentialHexKey(any()) } returns null
        mockkObject(HavenBridge)
        every { HavenBridge.verifyEvent(any()) } answers { TestNostrKey.verify(firstArg()) }
        mockkObject(NIP17Service)
        coEvery { NIP17Service.createGiftWrappedDMWithAmber(any(), any(), any(), any(), any(), any()) } answers {
            val id = (wraps.size + 1).toString(16).padStart(64, '0')
            wraps += id to arg<String>(4)
            """{"id":"$id","kind":1059,"pubkey":"${"e".repeat(64)}","content":"x","tags":[],"created_at":1,"sig":"f"}"""
        }
        start()
    }

    /** The app starting: the saved files are read again. */
    private fun start() {
        scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        val config = MutableStateFlow(
            HavenConfig(
                ownerNpub = "npub1owner", accountSigningModes = mapOf("npub1owner" to "amber"), appSupportDir = dir.absolutePath,
                dmRelays = emptyList(), feedRelays = listOf(readRelay), blastrRelays = listOf(readRelay),
            ),
        )
        val configStore = mockk<ConfigStore>(relaxed = true)
        every { configStore.config } returns config
        every { configStore.accountSwitches } returns emptyFlow()
        every { configStore.activeAccountHexPubkey } returns MutableStateFlow(me)
        nostr = realLists(configStore)
        service = DMService(
            configStore = configStore, credentialStore = CredentialStore, nostrService = nostr,
            amberSignerService = mockk<AmberSignerService>(relaxed = true).also { coEvery { it.nip04Encrypt(any(), any()) } returns "locked" },
            feedService = stubFeedService(),
        )
        service.loadedCacheKey = me
        service.publishDM = { event, url, _ -> service.publishAwaitOk(event, relays.local(url)) }
    }

    /** NostrService with its own lists, lookup sockets and saved files; the rest of it is not here. */
    private fun realLists(configStore: ConfigStore): NostrService {
        val n = mockk<NostrService>(relaxed = true)
        val dm = MutableStateFlow<Map<String, List<String>>>(emptyMap())
        val inbox = MutableStateFlow<Map<String, List<String>>>(emptyMap())
        val outbox = MutableStateFlow<Map<String, List<String>>>(emptyMap())
        val pool = LookupSocketPool(scope, { url -> WebSocketClient(relays.local(url), scope, trustLocalhost = true, autoReconnect = false) })
        val ledger = ReplaceableLedger { ProfileRepository.loadListStampsIfReady() }
        every { n.configStore } returns configStore
        every { n.scope } returns scope
        every { n.json } returns Json { ignoreUnknownKeys = true }
        every { n.profileRepository } returns ProfileRepository
        every { n.lookupPool } returns pool
        every { n.replaceableNewest } returns ledger
        every { n.relayListCreatedAt } returns RelayListBatch()
        every { n.relayListChecks } returns RelayListChecks()
        every { n._dmRelayLists } returns dm
        every { n.dmRelayLists } returns dm
        every { n.dmRelayBook } returns DMRelayBook(dm)
        every { n._relayLists } returns inbox
        every { n.relayLists } returns inbox
        every { n._outboxRelays } returns outbox
        every { n.outboxRelays } returns outbox
        every { n._profiles } returns MutableStateFlow(emptyMap())
        every { n.profiles } returns MutableStateFlow(emptyMap())
        every { n._serverLists } returns MutableStateFlow(emptyMap())
        every { n.profileDiskLoad } returns null
        every { n.profileSaveJob } returns null
        every { n.lastProfileSaveTime } returns 0L
        every { n.activeHexPubkey } answers { active }
        every { n.ownerHexPubkey } returns me
        every { n.npubToHex(any()) } returns me
        every { n.processRelayMessage(any(), any()) } answers { n.processRelayMessageImpl(firstArg(), secondArg()) }
        coEvery { n.signEventAsync(any(), any(), any(), any(), any(), any(), any(), any(), any()) } answers {
            NostrEvent(
                id = "4".repeat(62) + "%02x".format(signed.incrementAndGet()), pubkey = active, createdAt = now, kind = firstArg(),
                tags = thirdArg(), content = secondArg(), sig = "f",
            )
        }
        return n
    }

    @After
    fun tearDown() {
        service.scope.cancel()
        scope.cancel()
        relays.close()
        ProfileRepository.resetForTest()
        VerifiedEvents.clearForTest()
        unmockkObject(NIP17Service, HavenBridge, CredentialStore)
        Dispatchers.resetMain()
        dir.deleteRecursively()
    }

    // ── helpers ───────────────────────────────────────────────────────

    private fun list(at: Long, vararg urls: String, key: TestNostrKey = contact): JsonObject =
        key.event(10050, at, urls.map { listOf("relay", it) })

    private val savedFile get() = File(dir, "nostrvault_data/dm_relay_lists.json")

    /** The saved file as 3.5.4 and older wrote it: no dates. */
    private fun savedWithoutDates(vararg lists: Pair<String, List<String>>) = load(
        lists.joinToString(",", "{", "}") { (pk, urls) -> "\"$pk\":[${urls.joinToString(",") { "\"$it\"" }}]" },
    )

    private fun saved(at: Long?, checked: Long?, vararg urls: String) = load(
        """{"$them":{"relays":[${urls.joinToString(",") { "\"$it\"" }}],"at":$at,"checked":$checked}}""",
    )

    private fun load(text: String) {
        savedFile.parentFile!!.mkdirs()
        savedFile.writeText(text)
        reload()
    }

    private fun reload() {
        nostr.loadProfilesFromDisk()
        runBlocking { waitFor("the saved lists were not read") { nostr.dmRelayLists.value.isNotEmpty() } }
    }

    private suspend fun waitFor(what: String, timeoutMs: Long = 12_000, check: () -> Boolean) {
        assertTrue(what, withTimeoutOrNull(timeoutMs) { while (!check()) delay(10); true } ?: false)
    }

    private fun bubble(chat: String = them) = service._conversations.value.first { it.id == chat }.messages.last()

    /** Sends and waits until the bubble says sent or Not sent. */
    private fun send(chat: String = them, nip04: Boolean = false): DMMessage = runBlocking {
        service.sendMessage(chat, "hello", useNIP04 = nip04)
        settled(chat)
    }

    private suspend fun settled(chat: String = them): DMMessage {
        waitFor("still Sending") { bubble(chat).sendState != DMSendState.SENDING }
        return bubble(chat)
    }

    private fun got(url: String) = relays.relay(url).got.toList()
    private fun wrapsFor(pk: String) = wraps.filter { it.second == pk }.map { it.first }

    // ── the fault, and rules 1 to 3 ───────────────────────────────────

    /** Issue 4529: they moved, their old relays refuse, and an index still serves the old list. */
    @Test
    fun `a contact who moved gets the message on the new relays`() {
        savedWithoutDates(them to listOf(old1, old2))
        relays.relay(index).events += list(now - 10 * day, old1, old2)
        relays.relay(readRelay).events += list(now - 60, new1, new2)
        relays.relay(new1).accepts = true
        assertNull(send().sendState)
        assertEquals(wrapsFor(them), got(new1))
    }

    @Test
    fun `an old relay that still takes messages doesn't keep getting them`() {
        savedWithoutDates(them to listOf(old1, old2))
        relays.relay(readRelay).events += list(now - 60, new1)
        listOf(old1, old2, new1).forEach { relays.relay(it).accepts = true }
        assertNull(send().sendState)
        assertEquals(1, got(new1).size)
        assertEquals(emptyList<String>(), got(old1) + got(old2))
    }

    @Test
    fun `Try again reaches relays they moved to since`() {
        savedWithoutDates(them to listOf(old1))
        assertEquals(DMSendState.FAILED, send().sendState)
        relays.relay(readRelay).events += list(now - 5, new1)
        relays.relay(new1).accepts = true
        service.retrySend(them, bubble().id)
        runBlocking { waitFor("still Not sent") { bubble().sendState == null } }
        assertEquals("sealed a second time", 1, wrapsFor(them).size)
        assertEquals(wrapsFor(them), got(new1))
    }

    @Test
    fun `a list checked today is used at once`() {
        saved(at = now - 9 * day, checked = now - day + 600, old1)
        relays.relay(readRelay).events += list(now - 60, new1)
        relays.relay(old1).accepts = true
        assertNull(send().sendState)
        assertEquals(0, relays.listAsks())
        assertEquals(1, got(old1).size)
    }

    @Test
    fun `a list checked over a day ago is looked up first`() {
        saved(at = now - 9 * day, checked = now - day - 60, old1)
        relays.relay(readRelay).events += list(now - 60, new1)
        listOf(old1, new1).forEach { relays.relay(it).accepts = true }
        assertNull(send().sendState)
        assertEquals(1, got(new1).size)
        assertEquals(0, got(old1).size)
    }

    @Test
    fun `when no relay answers it waits 3 seconds and sends with the saved list`() {
        savedWithoutDates(them to listOf(old1))
        (NostrService.PROFILE_RELAYS + readRelay).forEach { relays.relay(it).silent = true }
        relays.relay(old1).accepts = true
        val began = System.nanoTime()
        assertNull(send().sendState)
        val took = (System.nanoTime() - began) / 1_000_000
        assertTrue("took $took ms", took in 2_500..4_500)
        assertEquals(1, got(old1).size)
        // Nobody answered, so it was not checked: the next message asks again.
        val asks = relays.listAsks()
        send()
        assertTrue(relays.listAsks() > asks)
    }

    @Test
    fun `every relay refusing brings one fresh lookup and the same wrap to the new ones`() {
        saved(at = now - 9 * day, checked = now - 60, old1, old2)
        relays.relay(readRelay).events += list(now - 30, old2, new1)
        relays.relay(new1).accepts = true
        assertNull(send().sendState)
        val wrap = wrapsFor(them)
        assertEquals("sealed a second time", 1, wrap.size)
        assertEquals(wrap, got(new1))
        assertEquals("a relay that said no was asked again", wrap, got(old2))
        assertEquals(1, relays.relay(readRelay).asked.count { 10050 in it })
    }

    @Test
    fun `one extra round at most, three relays in each`() {
        val more = (1..9).map { "wss://more-$it.example" }
        saved(at = now - 9 * day, checked = now - 60, old1, old2)
        relays.relay(readRelay).events += list(now - 30, *more.toTypedArray())
        val failed = send()
        assertEquals(DMSendState.FAILED, failed.sendState)
        assertEquals("None of their 5 relays took it.", failed.failure)
        assertEquals(3, more.sumOf { got(it).size })
        assertEquals(1, relays.relay(readRelay).asked.count { 10050 in it })
        assertTrue(service.canRetry(failed))
    }

    // ── rules 4 to 6: which list wins, and what is saved ──────────────

    @Test
    fun `an older copy never replaces a newer saved list`() {
        saved(at = now - day, checked = now - 2 * day, new1)
        relays.relay(index).events += list(now - 10 * day, old1)
        listOf(old1, new1).forEach { relays.relay(it).accepts = true }
        assertNull(send().sendState)
        assertEquals(1, got(new1).size)
        assertEquals(0, got(old1).size)
        assertEquals(listOf(new1), nostr.dmRelayLists.value[them])
    }

    @Test
    fun `an index with the old copy only doesn't lose the relays saved without a date`() {
        savedWithoutDates(them to listOf(new1))
        relays.relay(index).events += list(now - 10 * day, old1)
        relays.relay(new1).accepts = true
        assertNull(send().sendState)
        assertEquals(1, got(old1).size)
        assertEquals(got(old1), got(new1))
    }

    @Test
    fun `a forged list and one from the future count for nothing`() {
        savedWithoutDates(them to listOf(old1))
        val real = list(now - 60, new1)
        relays.relay(readRelay).events += JsonObject(real + ("tags" to list(now, new2).getValue("tags")))
        relays.relay(index).events += list(now + 30 * day, new2)
        listOf(old1, new2).forEach { relays.relay(it).accepts = true }
        assertNull(send().sendState)
        assertEquals(1, got(old1).size)
        assertEquals(0, got(new2).size)
    }

    @Test
    fun `the date and the check are saved, and hold after a restart`() {
        savedWithoutDates(them to listOf(old1), other to listOf(old2))
        relays.relay(readRelay).events += list(now - 60, new1)
        relays.relay(new1).accepts = true
        assertNull(send().sendState)
        runBlocking { waitFor("not saved") { savedFile.readText().contains(new1) } }
        scope.cancel()
        start()
        reload()
        val asks = relays.listAsks()
        assertNull(send().sendState)
        assertEquals("asked again after a restart", asks, relays.listAsks())
        assertEquals(2, got(new1).size)
        assertEquals("someone else's saved list was lost", listOf(old2), nostr.dmRelayLists.value[other])
    }

    @Test
    fun `their general relay list alone doesn't count as a check`() {
        saved(at = now - 9 * day, checked = now - 2 * day, old1)
        nostr.processRelayMessage("""["EVENT","x",${contact.event(10002, now - 5, listOf(listOf("r", new2)))}]""", readRelay)
        relays.relay(readRelay).events += list(now - 60, new1)
        relays.relay(new1).accepts = true
        assertNull(send().sendState)
        assertEquals(1, got(new1).size)
        assertEquals(0, got(old1).size)
    }

    // ── what doesn't change ───────────────────────────────────────────

    @Test
    fun `someone with no message relays still can't be reached`() {
        relays.relay(readRelay).events += contact.event(10002, now - 60, listOf(listOf("r", new1)))
        val why = runBlocking { runCatching { service.sendMessage(them, "hello") }.exceptionOrNull()?.message }
        assertEquals("Couldn't find a relay to reach them.", why)
        assertEquals(0, got(new1).size)
    }

    @Test
    fun `home and mesh relays in a new list are never sent to`() {
        savedWithoutDates(them to listOf(old1))
        relays.relay(readRelay).events += list(now - 60, "wss://192.168.1.20", "wss://vault.fips", new1)
        relays.relay(new1).accepts = true
        assertNull(send().sendState)
        assertEquals(0, got("wss://192.168.1.20").size + got("wss://vault.fips").size)
    }

    @Test
    fun `an older style message gets the second round too, signed once`() {
        saved(at = now - 9 * day, checked = now - 60, old1)
        relays.relay(readRelay).events += list(now - 30, new1)
        relays.relay(new1).accepts = true
        assertNull(send(nip04 = true).sendState)
        assertEquals(1, signed.get())
        assertEquals(got(old1), got(new1))
    }

    // ── group chats ───────────────────────────────────────────────────

    @Test
    fun `in a group only the person it missed gets a second round`() {
        val second = TestNostrKey()
        savedWithoutDates(them to listOf(old1), second.pubkey to listOf(old2))
        relays.relay(old2).accepts = true
        relays.relay(readRelay).events += list(now - 9 * day, old1)
        val room = DMRoom.id(listOf(them, second.pubkey))
        // Nothing newer yet: it misses them, and says so.
        assertEquals(DMSendState.FAILED, send(room).sendState)
        assertEquals(1, got(old2).size)
        relays.relay(readRelay).events += list(now - 5, new1)
        relays.relay(new1).accepts = true
        service.retrySend(room, bubble(room).id)
        runBlocking { waitFor("still Not sent") { bubble(room).sendState == null } }
        assertEquals(wrapsFor(them), got(new1))
        assertEquals("sent again to someone who has it", 1, got(old2).size)
        assertEquals("sealed a second time", 3, wraps.size)
    }

    @Test
    fun `a group message finds everyone's new relays before it goes out`() {
        val second = TestNostrKey()
        savedWithoutDates(them to listOf(old1), second.pubkey to listOf(old2))
        relays.relay(readRelay).events += list(now - 60, new1)
        relays.relay(readRelay).events += list(now - 60, new2, key = second)
        listOf(old1, old2, new1, new2).forEach { relays.relay(it).accepts = true }
        assertNull(send(DMRoom.id(listOf(them, second.pubkey))).sendState)
        assertEquals(wrapsFor(them), got(new1))
        assertEquals(wrapsFor(second.pubkey), got(new2))
        assertEquals(0, got(old1).size + got(old2).size)
    }

    // ── an account switch in mid-send ─────────────────────────────────

    @Test
    fun `a switch during the first lookup stops the message`() {
        savedWithoutDates(them to listOf(old1))
        relays.relay(readRelay).events += list(now - 60, new1)
        relays.relay(readRelay).onAsk = { active = other }
        listOf(old1, new1).forEach { relays.relay(it).accepts = true }
        val why = runBlocking { runCatching { service.sendMessage(them, "hello") }.exceptionOrNull() }
        assertTrue("$why", why is DMAccountSwitchedException)
        assertEquals(0, got(old1).size + got(new1).size)
    }

    @Test
    fun `a switch before the second round sends nothing more, and Try again still works back on the account`() {
        saved(at = now - 9 * day, checked = now - 60, old1)
        relays.relay(readRelay).events += list(now - 30, new1)
        relays.relay(new1).accepts = true
        relays.relay(readRelay).onAsk = { active = other }
        assertEquals(DMSendState.FAILED, send().sendState)
        assertEquals(0, got(new1).size)
        // On the other account a leftover Try again sends nothing.
        service.retrySend(them, bubble().id)
        assertEquals(DMSendState.FAILED, runBlocking { settled() }.sendState)
        assertEquals(0, got(new1).size)
        relays.relay(readRelay).onAsk = {}
        active = me
        service.retrySend(them, bubble().id)
        runBlocking { waitFor("still Not sent") { bubble().sendState == null } }
        assertEquals("sealed a second time", 1, wrapsFor(them).size)
        assertEquals(wrapsFor(them), got(new1))
    }
}
