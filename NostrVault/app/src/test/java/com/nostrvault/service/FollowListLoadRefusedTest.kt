package com.nostrvault.service

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.local.DeletedNotesStore
import com.nostrvault.relay.HavenBridge
import com.nostrvault.relay.HavenConfig
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.spyk
import io.mockk.unmockkAll
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.job
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.net.InetAddress

/**
 * The feed's own load, against two relays on this machine: a follow list every relay that counts refused is never put
 * on screen, and the newest real one is (Tod, #4135).
 */
@OptIn(ExperimentalCoroutinesApi::class)
class FollowListLoadRefusedTest {
    @get:Rule val tmp = TemporaryFolder()

    private val me = "a".repeat(64)
    private val npub = HavenBridge.encodeNpub(me)!!
    private val x = "1".repeat(64)
    private val y = "2".repeat(64)
    private val w = "3".repeat(64)
    private val now = System.currentTimeMillis() / 1000
    private val server = MockWebServer()

    @Volatile private var active = me

    /** Runs as the account's relay list is looked up. */
    @Volatile private var onRelayLookup: () -> Unit = {}

    /** What each relay (by path) holds. */
    private val held = mutableMapOf<String, ContactManager.ListCopy>()
    private lateinit var feed: FeedService

    private fun list(at: Long, vararg people: String) = ContactManager.ListCopy(me, people.map { listOf("p", it) }, "", at)

    @Before
    fun setUp() {
        Dispatchers.setMain(UnconfinedTestDispatcher())
        val deleted = DeletedNotesStore(tmp.root)
        mockkObject(DeletedNotesStore.Companion, HavenBridge)
        every { DeletedNotesStore.shared } returns deleted
        every { HavenBridge.verifyEvent(any()) } returns true
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest) = MockResponse().withWebSocketUpgrade(Relay(request.path!!.trim('/')))
        }
        server.start(InetAddress.getByName("127.0.0.1"), 0)
        feed = open()
    }

    private fun open(): FeedService {
        val url = "ws://127.0.0.1:${server.port}"
        // Only the two relays here: with no write relays set, the app would ask its default ones, on the internet.
        val config = spyk(HavenConfig(ownerNpub = npub)) {
            every { nostrURL } returns "$url/vault"
            every { inboxRelays } returns listOf("$url/other")
            every { activeBlastrRelays } returns listOf("$url/other")
        }
        val store = mockk<ConfigStore>(relaxed = true) {
            every { this@mockk.config } returns MutableStateFlow(config)
            every { activeAccountHexPubkey } returns MutableStateFlow(me)
            every { accountSwitches } returns MutableSharedFlow()
        }
        val nostr = mockk<NostrService>(relaxed = true)
        every { nostr.configStore } returns store
        every { nostr.activeHexPubkey } answers { active }
        coEvery { nostr.ownListRelays(me) } answers { onRelayLookup(); listOf("$url/other/") }
        val context = mockk<android.content.Context>(relaxed = true) { every { filesDir } returns tmp.root }
        return FeedService(
            appContext = context,
            configStore = store,
            nostrService = nostr,
            feedFilterEngine = mockk(relaxed = true),
            engagementTracker = mockk(relaxed = true),
            blobNoteIndexStore = mockk(relaxed = true),
            contactManager = ContactManager,
            imageLoader = mockk(relaxed = true),
            notificationManager = mockk(relaxed = true),
            followingBackupService = FollowingBackupService(context),
            lookupPool = mockk(relaxed = true),
            discoveryReach = mockk(relaxed = true) { every { admitted } returns com.nostrvault.data.model.DiscoveryReach.Admitted.NONE },
        )
    }

    private inner class Relay(val name: String) : WebSocketListener() {
        override fun onMessage(webSocket: WebSocket, text: String) {
            if (!text.startsWith("[\"REQ\"")) return
            val sub = text.substringAfter(",\"").substringBefore('"')
            held[name]?.let { list ->
                val tags = list.tags.joinToString(",", "[", "]") { tag -> tag.joinToString(",", "[", "]") { "\"$it\"" } }
                webSocket.send("""["EVENT","$sub",{"id":"${"f".repeat(64)}","pubkey":"$me","created_at":${list.createdAt},"kind":3,"tags":$tags,"content":"","sig":""}]""")
            }
            webSocket.send("[\"EOSE\",\"$sub\"]")
        }
        override fun onClosing(webSocket: WebSocket, code: Int, reason: String) { webSocket.close(1000, null) }
    }

    @After
    fun tearDown() {
        runBlocking { feed.scope.coroutineContext.job.cancelAndJoin() }
        runCatching { server.shutdown() }
        unmockkAll()
        Dispatchers.resetMain()
    }

    @Test
    fun `the newest list that wasn't refused is loaded`() = runBlocking {
        val refused = list(now - 10, x)
        feed.refusedLists.refused(refused, list(now - 1000, y))
        held["vault"] = refused
        held["other"] = list(now - 500, y, w)
        feed.loadContactList()
        assertEquals(listOf(y, w), feed.followedPubkeys.value)
        assertEquals(now - 500, feed.knownContactList?.createdAt)
    }

    @Test
    fun `only the refused one found is the list under it`() = runBlocking {
        val refused = list(now - 10, x)
        feed.refusedLists.refused(refused, list(now - 1000, y))
        held["vault"] = refused
        feed.loadContactList()
        assertEquals(listOf(y), feed.followedPubkeys.value)
        assertEquals(list(now - 1000, y), feed.knownContactList)
    }

    @Test
    fun `after a relaunch the refused list still isn't the one shown`() = runBlocking {
        val refused = list(now - 10, x)
        feed.refusedLists.refused(refused, list(now - 1000, y))
        // Saved on this phone when it was signed, as every follow is.
        FollowingBackupService(mockk(relaxed = true) { every { filesDir } returns tmp.root })
            .maybeCreateSnapshot(listOf(x), refused.tags, "", refused.createdAt, npub)
        held["vault"] = refused
        feed.scope.coroutineContext.job.cancelAndJoin()
        feed = open()
        feed.loadContactList()
        assertEquals(listOf(y), feed.followedPubkeys.value)
    }

    @Test
    fun `a refused list one of the account's own relays has after all is shown`() = runBlocking {
        val refused = list(now - 10, x)
        val later = list(now - 5, x, w)
        feed.refusedLists.refused(refused, list(now - 1000, y))
        feed.refusedLists.refused(later, refused)
        feed.ownContactListCreatedAt = later.createdAt
        feed.ownContactListAccountKey = npub
        held["vault"] = later
        feed.loadContactList()
        assertEquals("the vault alone doesn't count", listOf(y), feed.followedPubkeys.value)
        held["other"] = refused
        feed.loadContactList()
        assertEquals(listOf(x), feed.followedPubkeys.value)
        assertEquals(refused, feed.knownContactList)
        feed.scope.coroutineContext.job.cancelAndJoin()
        feed = open()
        held.remove("other")
        feed.loadContactList()
        assertEquals("saved: the later one goes back to it", listOf(x), feed.followedPubkeys.value)
    }

    @Test
    fun `a list nobody refused is loaded as it is`() = runBlocking {
        held["vault"] = list(now - 10, x)
        held["other"] = list(now - 500, y, w)
        feed.loadContactList()
        assertEquals(listOf(x), feed.followedPubkeys.value)
    }

    /** A load that the switch to another account cut short: nothing of [me]'s list may be left for that one. */
    private suspend fun nothingKept(shown: List<String>) {
        feed._followedPubkeys.value = shown
        feed.loadContactList()
        assertEquals(null, feed.knownContactList)
        assertEquals(shown, feed.followedPubkeys.value)
        assertEquals(emptyList<List<String>>(), feed.contactListTags)
        assertFalse(feed.contactListConfirmed)
        assertFalse("the next load, or a tap, can start", feed._isLoadingContacts.value)
        assertEquals(0, FollowingBackupService(mockk { every { filesDir } returns tmp.root }).snapshotsFor(npub).size)
    }

    @Test
    fun `a switch while the relay list is looked up drops the old account's list`() = runBlocking {
        val refused = list(now - 10, x)
        feed.refusedLists.refused(refused, list(now - 1000, y))
        held["other"] = refused
        onRelayLookup = { active = "b".repeat(64) }
        nothingKept(listOf(w))
    }

    @Test
    fun `a switch while the relays answer drops it too, an older list and none at all as well`() = runBlocking {
        every { HavenBridge.verifyEvent(any()) } answers { active = "b".repeat(64); true }
        held["other"] = list(now - 10, x)
        nothingKept(listOf(w))
        active = me
        feed.ownContactListCreatedAt = now
        nothingKept(listOf(w))
    }

    @Test
    fun `a follow tapped before the switch isn't made as the other account`() = runBlocking {
        held["other"] = list(now - 10, x)
        every { HavenBridge.verifyEvent(any()) } answers { active = "b".repeat(64); true }
        feed.contactListConfirmed = true
        feed._hasAttemptedContactLoad.value = true
        feed.pendingFollowActions += FeedService.PendingFollow(w, true, feed.currentSnapshotKey())
        feed.loadContactList()
        assertEquals("still waiting", 1, feed.pendingFollowActions.size)
        assertEquals(emptyList<String>(), feed.followedPubkeys.value)
    }
}
