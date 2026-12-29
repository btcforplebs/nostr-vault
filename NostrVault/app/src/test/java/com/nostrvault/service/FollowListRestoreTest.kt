package com.nostrvault.service

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.local.DeletedNotesStore
import com.nostrvault.data.model.PostingAccount
import com.nostrvault.relay.HavenBridge
import com.nostrvault.relay.HavenConfig
import com.nostrvault.relay.RelayForegroundService
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.mockkStatic
import io.mockk.unmockkAll
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.job
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import kotlinx.coroutines.withContext
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.security.SecureRandom
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

/**
 * Restoring a follow list from List backups, a copy saved on this phone included: only for the open account, the list
 * it replaces kept in the vault first, a newer list said before the tap, and a restore that fails says so and leaves
 * the list from before on screen (Android hunt 2026-12-22, bug 10). The vault and the relays are fakes in memory.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class FollowListRestoreTest {
    @get:Rule val tmp = TemporaryFolder()

    private fun throwaway() = ByteArray(32).also { SecureRandom().nextBytes(it) }.joinToString("") { "%02x".format(it) }

    private val me = throwaway()
    private val other = throwaway()
    private val x = throwaway()
    private val y = throwaway()
    private val z = throwaway()
    private val npub = HavenBridge.encodeNpub(me)!!
    private val now = System.currentTimeMillis() / 1000

    private val active = MutableStateFlow(me)
    private val config = MutableStateFlow(HavenConfig(ownerNpub = npub, ownerHexKey = throwaway(), accountNpubs = listOf(HavenBridge.encodeNpub(other)!!)))
    private val nostr = mockk<NostrService>(relaxed = true)
    private lateinit var feed: FeedService
    private lateinit var saved: FollowingBackupService
    private lateinit var lists: ListBackupService

    /** The list on the relays now, on none of them when null. */
    private var onRelays: NostrEvent? = follows("relay", now - 1000, y)
    private var relaysAnswer = true
    private var vaultAnswers = true
    private val vault = mutableListOf<NostrEvent>()
    private var vaultTakes = true
    private var outcome = BroadcastTally.Outcome.ACCEPTED

    /** The next answers in turn, before [outcome]. */
    private val outcomes = ConcurrentLinkedQueue<BroadcastTally.Outcome>()

    /** A Write relay of the app or a desktop Vault takes a list every relay that counts refused. */
    private var sideRelayTakes = false
    private val steps = java.util.Collections.synchronizedList(mutableListOf<String>())
    private val posted = java.util.concurrent.CopyOnWriteArrayList<NostrEvent>()

    private fun follows(id: String, at: Long, vararg people: String, by: String = me) =
        NostrEvent(id, by, at, 3, people.map { listOf("p", it) } + listOf(listOf("t", "nostr")), "content", "sig")

    @Before
    fun setUp() {
        Dispatchers.setMain(UnconfinedTestDispatcher())
        val deleted = DeletedNotesStore(tmp.root)
        mockkObject(DeletedNotesStore.Companion)
        every { DeletedNotesStore.shared } returns deleted
        val store = mockk<ConfigStore>(relaxed = true) {
            every { this@mockk.config } returns this@FollowListRestoreTest.config
            every { activeAccountHexPubkey } returns active
            every { accountSwitches } returns MutableSharedFlow()
        }
        every { nostr.configStore } returns store
        every { nostr.lockPostingAccount() } returns PostingAccount.Lock(npub = npub, hex = me)
        every { nostr.activeHexPubkey } answers { active.value }
        every { nostr.profiles } returns MutableStateFlow(emptyMap())
        coEvery { nostr.ownListRelays(any()) } returns listOf("wss://own.example", "wss://own2.example")
        coEvery { nostr.lookupNewestReplaceable(3, any(), any(), any(), any()) } answers {
            if (relaysAnswer) NostrService.ReplaceableLookup(onRelays, asked = 3, answered = 3, answeredBy = setOf("wss://own.example", "wss://own2.example", "wss://third.example"))
            else NostrService.ReplaceableLookup(null, asked = 3, answered = 0)
        }
        coEvery { nostr.signEventAsync(3, any(), any(), any(), any(), any(), any(), any(), any()) } answers {
            val again = steps.count { it == "sign" }
            steps += "sign"
            // A real retry comes seconds later: the broadcast tries for 11 s before it gives up.
            NostrEvent(if (again == 0) "signed" else "signed$again", active.value, maxOf(now + again, arg<Long>(7)), 3, thirdArg(), secondArg(), "sig")
        }
        every { nostr.postEvent(any(), any()) } answers {
            steps += "post"
            posted += firstArg<NostrEvent>()
            val answer = outcomes.poll() ?: outcome
            if (answer == BroadcastTally.Outcome.ACCEPTED || sideRelayTakes) onRelays = firstArg()
            secondArg<((BroadcastTally.Outcome) -> Unit)?>()?.invoke(answer)
        }
        mockkObject(VaultSocket)
        coEvery { VaultSocket.queryAll(any(), any(), any(), any()) } answers {
            if (!vaultAnswers) null else if ("#v" in secondArg<String>()) emptyList() else vault.filter { active.value in secondArg<String>() && it.pubkey == active.value }
        }
        coEvery { VaultSocket.publish(any(), any(), any(), any()) } answers {
            steps += "vault ${secondArg<NostrEvent>().id}"
            if (vaultTakes) vault += secondArg<NostrEvent>()
            vaultTakes
        }
        RelayForegroundService._readyForConnections.value = true

        open(store)
        // The feed's own reload, without sockets: the newest list the vault or a relay has, by its rule for a refused one.
        mockkStatic("com.nostrvault.service.FeedServiceContactListRefreshKt")
        coEvery { any<FeedService>().refreshContactList() } answers { reload() }
    }

    /** The app's services as a launch makes them; again for a relaunch. */
    private fun open(store: ConfigStore = nostr.configStore) {
        val context = mockk<android.content.Context>(relaxed = true) { every { filesDir } returns tmp.root }
        saved = FollowingBackupService(context)
        feed = FeedService(
            appContext = context,
            configStore = store,
            nostrService = nostr,
            feedFilterEngine = mockk(relaxed = true),
            engagementTracker = mockk(relaxed = true),
            blobNoteIndexStore = mockk(relaxed = true),
            contactManager = ContactManager,
            imageLoader = mockk(relaxed = true),
            notificationManager = mockk(relaxed = true),
            followingBackupService = saved,
            lookupPool = mockk(relaxed = true),
            discoveryReach = mockk(relaxed = true) { every { admitted } returns com.nostrvault.data.model.DiscoveryReach.Admitted.NONE },
        )
        feed._followedPubkeys.value = listOf(y)
        lists = ListBackupService(context, store, nostr, feed, saved)
    }

    private fun reload() {
        val newest = (vault + listOfNotNull(onRelays)).maxByOrNull { it.createdAt } ?: return
        val list = ContactManager.ListCopy(newest.pubkey, newest.tags, newest.content, newest.createdAt)
        if (newest.createdAt != feed.refusedContactListCreatedAt && feed.refusedLists.settled(list) == list) feed._followedPubkeys.value = ContactManager.parseContactList(newest.tags).pubkeys
    }

    @After
    fun tearDown() {
        runBlocking { feed.scope.coroutineContext.job.cancelAndJoin() }
        RelayForegroundService._readyForConnections.value = false
        unmockkAll()
        Dispatchers.resetMain()
    }

    private fun save(at: Long, vararg people: String) =
        saved.maybeCreateSnapshot(people.toList(), people.map { listOf("p", it) }, "", at, npub)

    /** The oldest copy on this phone: people [x]. */
    private fun copy(): ListVersion {
        save(now - 5000, x)
        return lists.followCopies(me).last()
    }

    private suspend fun shown(old: ListVersion) = lists.previewNow(old).getOrThrow()

    private fun people(e: NostrEvent) = e.tags.filter { it[0] == "p" }.map { it[1] }

    @Test
    fun `a copy on this phone is restored, the list it replaces kept in the vault first`() = runBlocking {
        val old = copy()
        val preview = shown(old)
        assertEquals("relay", preview.current?.id)
        assertEquals(setOf("p\u0000$x"), preview.comeBack)
        assertEquals("the copy never held the hashtag: it stays", setOf("p\u0000$y"), preview.go)
        assertNull(lists.restore(old, preview))
        assertEquals(listOf("vault relay", "sign", "vault signed", "post"), steps)
        assertEquals(listOf(x), people(posted.single()))
        assertTrue(listOf("t", "nostr") in posted.single().tags)
        assertEquals("content", posted.single().content)
        assertEquals(listOf(x), feed.followedPubkeys.value)
    }

    @Test
    fun `nothing is signed when the vault can't keep the list it replaces`() = runBlocking {
        val old = copy()
        val preview = shown(old)
        vaultTakes = false
        assertTrue(lists.restore(old, preview)!!.contains("couldn't be undone"))
        assertEquals(listOf("vault relay"), steps)
        assertEquals(listOf(y), feed.followedPubkeys.value)
    }

    @Test
    fun `no answer from the vault, no restore`() = runBlocking {
        val old = copy()
        vaultAnswers = false
        assertTrue(lists.previewNow(old).exceptionOrNull()!!.message!!.startsWith("Your vault didn't answer"))
    }

    @Test
    fun `with an external relay the page says why, not to try again`() = runBlocking {
        val old = copy()
        config.value = config.value.copy(useExternalRelay = true, externalRelayURL = "wss://mine.example")
        val why = lists.previewNow(old).exceptionOrNull()!!.message!!
        assertEquals(ListBackupService.EXTERNAL_RELAY, why)
        assertFalse(why.contains("again"))
        assertEquals(ListBackupService.State.EXTERNAL, lists.state.value)
        assertTrue(steps.isEmpty())
    }

    @Test
    fun `a list only the vault has counts as the one replaced`() = runBlocking {
        val old = copy()
        vault += follows("vaultonly", now - 10, y, z)
        assertEquals("vaultonly", shown(old).current?.id)
    }

    @Test
    fun `a newer list only this phone has is said before the tap`() = runBlocking {
        val old = copy()
        save(now - 100, y, z)
        val newer = shown(old).newerElsewhere!!
        assertEquals(now - 100, newer.createdAt)
        assertTrue(FollowListCopies.newerLine(newer, "2 follows", "today").startsWith("This device has a newer copy of your follows, from today: 2 follows."))
        save(now - 50, y)
        assertNull("the relays' own people again", shown(old).newerElsewhere)
    }

    @Test
    fun `a newer list a scan found is said too`() = runBlocking {
        val old = copy()
        val scanned = ListVersion.of(follows("scanned", now - 100, z))
        assertEquals(scanned, lists.previewNow(old, listOf(scanned)).getOrThrow().newerElsewhere)
        val others = ListVersion.of(follows("scanned", now - 100, z, by = other))
        assertNull(lists.previewNow(old, listOf(others)).getOrThrow().newerElsewhere)
    }

    @Test
    fun `a list saved here after the page showed the changes stops the restore`() = runBlocking {
        val old = copy()
        val preview = shown(old)
        save(now - 5, y, z)
        assertEquals(FollowListCopies.CHANGED_HERE, lists.restore(old, preview))
        assertTrue(steps.isEmpty())
        // Shown and confirmed, it goes ahead.
        assertNull(lists.restore(old, shown(old)))
    }

    @Test
    fun `a restore asks the relays the feed loads the list from`() = runBlocking {
        config.value = config.value.copy(inboxRelays = listOf("wss://inbox.example"))
        val asked = mutableListOf<List<String>>()
        coEvery { nostr.lookupNewestReplaceable(3, me, capture(asked), any(), any()) } returns
            NostrService.ReplaceableLookup(onRelays, asked = 3, answered = 3, answeredBy = setOf("wss://own.example", "wss://own2.example"))
        val old = copy()
        lists.restore(old, shown(old))
        assertEquals(2, asked.size)
        assertTrue(asked.all { "wss://inbox.example" in it })
    }

    @Test
    fun `copies are only the open account's, and another's are refused`() = runBlocking {
        val old = copy()
        val preview = shown(old)
        saved.maybeCreateSnapshot(listOf(z), listOf(listOf("p", z)), "", now - 10, HavenBridge.encodeNpub(other)!!)
        assertEquals(emptyList<ListVersion>(), lists.followCopies(other))
        switchTo(other)
        assertEquals("never the other account's under this one's name", emptyList<ListVersion>(), lists.followCopies(me))
        assertEquals(listOf(other), lists.followCopies(other).map { it.pubkey })
        assertTrue(lists.previewNow(old).isFailure)
        assertEquals(ListBackupService.OTHER_ACCOUNT, lists.restore(old, preview))
        lists.deleteFollowCopy(old)
        assertTrue(steps.isEmpty())
        switchTo(me)
        assertEquals(listOf(old), lists.followCopies(me))
    }

    private fun switchTo(hex: String) {
        config.value = config.value.copy(activeAccountNpub = HavenBridge.encodeNpub(hex))
        active.value = hex
    }

    @Test
    fun `an account switch while it is signed stops the restore`() = runBlocking {
        val old = copy()
        val preview = shown(old)
        coEvery { nostr.signEventAsync(3, any(), any(), any(), any(), any(), any(), any(), any()) } answers {
            switchTo(other)
            follows("signed", now, x)
        }
        assertTrue(lists.restore(old, preview)!!.contains("switched accounts"))
        assertEquals(listOf("vault relay"), steps)
        assertTrue(posted.isEmpty())
    }

    @Test
    fun `relays that don't answer stop it, and the old list stays`() = runBlocking {
        val old = copy()
        val preview = shown(old)
        relaysAnswer = false
        assertEquals(ListMerge.NOT_ANSWERED, lists.restore(old, preview))
        assertTrue(lists.previewNow(old).isFailure)
        assertTrue(steps.isEmpty())
        assertEquals(listOf(y), feed.followedPubkeys.value)
    }

    @Test
    fun `a signer that refuses is said, and the old list stays`() = runBlocking {
        val old = copy()
        val preview = shown(old)
        coEvery { nostr.signEventAsync(3, any(), any(), any(), any(), any(), any(), any(), any()) } throws IllegalStateException("no")
        assertTrue(lists.restore(old, preview)!!.contains("couldn't be signed"))
        assertTrue(posted.isEmpty())
        assertEquals(listOf(y), feed.followedPubkeys.value)
    }

    @Test
    fun `a list every relay refuses is said, never shown, and can be restored again`() = runBlocking {
        val old = copy()
        val preview = shown(old)
        outcome = BroadcastTally.Outcome.REFUSED
        assertEquals(FollowListCopies.NOT_TAKEN, lists.restore(old, preview))
        assertEquals(listOf(y), feed.followedPubkeys.value)
        reload() // the vault holds the refused list: still not the one to show
        assertEquals(listOf(y), feed.followedPubkeys.value)

        outcome = BroadcastTally.Outcome.ACCEPTED
        val again = shown(old)
        assertEquals("what the relays have is what it replaces", "relay", again.current?.id)
        assertTrue(again.changesSomething)
        assertNull(lists.restore(old, again))
        assertEquals(listOf(x), feed.followedPubkeys.value)
    }

    @Test
    fun `the restored list is on screen only once a relay took it`() = runBlocking {
        val old = copy()
        val preview = shown(old)
        val answer = CompletableDeferred<(BroadcastTally.Outcome) -> Unit>()
        every { nostr.postEvent(any(), any()) } answers { onRelays = firstArg(); answer.complete(secondArg()) }
        val restoring = async(Dispatchers.IO) { lists.restore(old, preview) }
        val relay = answer.await()
        delay(50)
        assertFalse(restoring.isCompleted)
        reload()
        assertEquals(listOf(y), feed.followedPubkeys.value)
        assertTrue("a follow tapped meanwhile waits", feed.contactListPublishMutex.isLocked)
        relay(BroadcastTally.Outcome.ACCEPTED)
        assertNull(restoring.await())
        assertEquals(listOf(x), feed.followedPubkeys.value)
        assertFalse(feed.contactListPublishMutex.isLocked)
    }

    /** Restores the oldest copy, refused by every relay that counts, then follows [z]: who that follow published. */
    private suspend fun refusedThenFollow(): List<String> {
        val old = copy()
        outcomes += BroadcastTally.Outcome.REFUSED
        assertEquals(FollowListCopies.NOT_TAKEN, lists.restore(old, shown(old)))
        assertEquals(listOf(y), feed.followedPubkeys.value)
        return follow(z)
    }

    /** Follows [person] once the feed has loaded; who the list it published names. */
    private fun follow(person: String): List<String> {
        val before = posted.size
        feed._hasAttemptedContactLoad.value = true
        feed.contactListConfirmed = true
        assertTrue(feed.followUser(person).isSuccess)
        waitFor("no follow published") { posted.size > before }
        return people(posted.last())
    }

    private fun waitFor(what: String, met: () -> Boolean) {
        val until = System.currentTimeMillis() + 5_000
        while (!met()) { check(System.currentTimeMillis() < until) { what }; Thread.sleep(10) }
    }

    @Test
    fun `a follow after a refused restore keeps the real list`() = runBlocking {
        assertEquals(listOf(y, z), refusedThenFollow())
    }

    @Test
    fun `also when another relay kept the refused list`() = runBlocking {
        sideRelayTakes = true
        assertEquals("never the refused list with one more person", listOf(y, z), refusedThenFollow())
        assertTrue("or that relay would keep the refused one", posted.last().createdAt > posted.first().createdAt)
    }

    @Test
    fun `a follow after a restore that went out builds on it`() = runBlocking {
        val old = copy()
        assertNull(lists.restore(old, shown(old)))
        assertEquals(listOf(x, z), follow(z))
    }

    @Test
    fun `a refused restore another relay kept can be restored again`() = runBlocking {
        val old = copy()
        vault += onRelays!!
        sideRelayTakes = true
        outcomes += BroadcastTally.Outcome.REFUSED
        assertEquals(FollowListCopies.NOT_TAKEN, lists.restore(old, shown(old)))
        val again = shown(old)
        assertEquals("what it replaces is the real list, not the refused one", "relay", again.current?.id)
        assertTrue(again.changesSomething)
        assertNull(lists.restore(old, again))
        assertTrue(posted.last().createdAt > posted.first().createdAt)
    }

    /** The next lookups: [lists], each on its own relay. */
    private fun relaysHold(vararg lists: NostrEvent) =
        relaysHold(*lists.withIndex().map { (i, list) -> "wss://relay$i.example" to list }.toTypedArray())

    /** The next lookups: what each relay has. */
    private fun relaysHold(vararg on: Pair<String, NostrEvent>) = coEvery { nostr.lookupNewestReplaceable(3, me, any(), any(), any()) } returns
        NostrService.ReplaceableLookup(
            on.map { it.second }.maxByOrNull { it.createdAt }, asked = 3, answered = 3,
            answeredBy = setOf("wss://own.example", "wss://own2.example", "wss://third.example"),
            newestBy = on.toMap(),
        )

    @Test
    fun `a list another device published before the refused restore is kept`() = runBlocking {
        val w = throwaway()
        val old = copy()
        outcomes += BroadcastTally.Outcome.REFUSED
        assertEquals(FollowListCopies.NOT_TAKEN, lists.restore(old, shown(old)))
        // One relay has the refused list, another the one from the other device, dated before it.
        val theirs = follows("theirs", now - 20, y, w)
        relaysHold(posted.single(), theirs)
        assertEquals("theirs", shown(old).current?.id)
        assertEquals(listOf(y, w, z), follow(z))
    }

    @Test
    fun `a restore and a follow tapped during it, both refused, end on the last real list`() = runBlocking {
        val w = throwaway()
        // The newest list has someone the screen doesn't show yet.
        onRelays = follows("relay", now - 1000, y, w)
        val old = copy()
        val preview = shown(old)
        feed._hasAttemptedContactLoad.value = true
        feed.contactListConfirmed = true
        val answers = LinkedBlockingQueue<(BroadcastTally.Outcome) -> Unit>()
        every { nostr.postEvent(any(), any()) } answers { posted += firstArg<NostrEvent>(); onRelays = firstArg(); answers.put(secondArg()) }
        val restoring = async(Dispatchers.IO) { lists.restore(old, preview) }
        val restore = withContext(Dispatchers.IO) { answers.take() }
        feed.followUser(z)
        assertEquals(listOf(y, z), feed.followedPubkeys.value)
        restore(BroadcastTally.Outcome.REFUSED)
        assertEquals(FollowListCopies.NOT_TAKEN, restoring.await())
        val follow = withContext(Dispatchers.IO) { answers.take() }
        assertEquals(listOf(y, w, z), people(posted.last()))
        waitFor("the signed list isn't shown") { feed.followedPubkeys.value == listOf(y, w, z) }
        follow(BroadcastTally.Outcome.REFUSED)
        waitFor("still ${feed.followedPubkeys.value.size} on screen") { feed.followedPubkeys.value == listOf(y, w) }
    }

    @Test
    fun `two follows, the first refused and the second not signed, end on the last real list`() = runBlocking {
        val answers = LinkedBlockingQueue<(BroadcastTally.Outcome) -> Unit>()
        every { nostr.postEvent(any(), any()) } answers { answers.put(secondArg()) }
        feed._hasAttemptedContactLoad.value = true
        feed.contactListConfirmed = true
        val signing = CompletableDeferred<Unit>()
        feed.followUser(x)
        val first = withContext(Dispatchers.IO) { answers.take() }
        coEvery { nostr.signEventAsync(3, any(), any(), any(), any(), any(), any(), any(), any()) } coAnswers { signing.await(); null }
        feed.followUser(z)
        first(BroadcastTally.Outcome.REFUSED)
        delay(100)
        signing.complete(Unit)
        waitFor("not back to the real list") { feed.followedPubkeys.value == listOf(y) }
    }

    /** Follows [x], then [z] on top of it, both on their way; the relays' answers to each. */
    private suspend fun twoFollows(): List<(BroadcastTally.Outcome) -> Unit> {
        val answers = LinkedBlockingQueue<(BroadcastTally.Outcome) -> Unit>()
        every { nostr.postEvent(any(), any()) } answers { posted += firstArg<NostrEvent>(); answers.put(secondArg()) }
        feed._hasAttemptedContactLoad.value = true
        feed.contactListConfirmed = true
        feed.followUser(x)
        val first = withContext(Dispatchers.IO) { answers.take() }
        waitFor("the first isn't saved") { feed.contactListTags.any { x in it } }
        feed.followUser(z)
        val both = listOf(first, withContext(Dispatchers.IO) { answers.take() })
        waitFor("the second isn't saved") { feed.contactListTags.any { z in it } }
        assertEquals("the second is built on the first", listOf(y, x, z), people(posted.last()))
        assertEquals(listOf(y, x, z), feed.followedPubkeys.value)
        return both
    }

    @Test
    fun `two quick follows, both refused, end on the last real list`() = runBlocking {
        val (first, second) = twoFollows()
        first(BroadcastTally.Outcome.REFUSED)
        second(BroadcastTally.Outcome.REFUSED)
        waitFor("still ${feed.followedPubkeys.value.size} on screen") { feed.followedPubkeys.value == listOf(y) }
        assertEquals(listOf(y), ContactManager.parseContactList(feed.knownContactList!!.tags).pubkeys)
    }

    @Test
    fun `also when the second is refused first`() = runBlocking {
        val (first, second) = twoFollows()
        second(BroadcastTally.Outcome.REFUSED)
        waitFor("the second still shows") { feed.followedPubkeys.value == listOf(y, x) }
        first(BroadcastTally.Outcome.REFUSED)
        waitFor("the first still shows") { feed.followedPubkeys.value == listOf(y) }
    }

    @Test
    fun `a refused restore a reload already showed goes back to the list before`() = runBlocking {
        val old = copy()
        val preview = shown(old)
        every { nostr.postEvent(any(), any()) } answers {
            feed._followedPubkeys.value = listOf(x) // a reload read the vault just before
            secondArg<(BroadcastTally.Outcome) -> Unit>()(BroadcastTally.Outcome.REFUSED)
        }
        assertEquals(FollowListCopies.NOT_TAKEN, lists.restore(old, preview))
        assertEquals(listOf(y), feed.followedPubkeys.value)
    }

    @Test
    fun `after a relaunch the refused restore is still neither the newest list nor published`() = runBlocking {
        val old = copy()
        vault += onRelays!!
        sideRelayTakes = true
        outcomes += BroadcastTally.Outcome.REFUSED
        assertEquals(FollowListCopies.NOT_TAKEN, lists.restore(old, shown(old)))
        relaunch()
        val again = shown(old)
        assertEquals("relay", again.current?.id)
        assertTrue(again.changesSomething)
        assertEquals(listOf(y, z), follow(z))
    }

    @Test
    fun `undo after a nuclear unfollow stops when this phone has a newer list`() = runBlocking {
        val before = ListVersion.of(follows("before", now - 3000, x))
        save(now - 100, y, z)
        assertEquals(FollowListCopies.UNDO_NEWER, lists.undoUnfollow(before))
        assertTrue(steps.isEmpty())
        // Gone from this phone, the undo goes ahead.
        lists.deleteFollowCopy(lists.followCopies(me).first())
        assertNull(lists.undoUnfollow(before))
        assertEquals(listOf(x), people(posted.single()))
    }

    @Test
    fun `a follow every relay refused is no newer list on this phone`() = runBlocking {
        val old = copy()
        outcomes += BroadcastTally.Outcome.REFUSED
        follow(z)
        waitFor("not back") { feed.followedPubkeys.value == listOf(y) }
        assertEquals("the copy is still listed", 2, lists.followCopies(me).size)
        assertNull(shown(old).newerElsewhere)
        assertNull("nor when Scan Relays finds it", lists.previewNow(old, listOf(ListVersion.of(posted.last()))).getOrThrow().newerElsewhere)
        assertNull(lists.undoUnfollow(ListVersion.of(follows("before", now - 3000, x))))
    }

    /** Closes the app and opens it again, showing [y] as it did. */
    private suspend fun relaunch() {
        feed.scope.coroutineContext.job.cancelAndJoin()
        open()
    }

    /** Restores the oldest copy, every relay refusing it: the list it signed. */
    private suspend fun refusedRestore(): NostrEvent {
        val old = copy()
        outcomes += BroadcastTally.Outcome.REFUSED
        assertEquals(FollowListCopies.NOT_TAKEN, lists.restore(old, shown(old)))
        return posted.last()
    }

    @Test
    fun `a refused restore one of your own relays has after all is the newest list again`() = runBlocking {
        val restored = refusedRestore()
        relaysHold("wss://OWN.example/" to restored)
        assertEquals("the next follow keeps it", listOf(x, z), follow(z))
        relaunch()
        // Known as real after a relaunch too, though now only a relay that doesn't count has it.
        relaysHold("wss://third.example" to restored)
        assertEquals(restored.id, shown(copy()).current?.id)
    }

    @Test
    fun `List backups takes it as the newest list too, also after a relaunch`() = runBlocking {
        val restored = refusedRestore()
        relaunch()
        relaysHold("wss://third.example" to restored)
        assertTrue("a relay that doesn't count changes nothing", lists.previewNow(copy()).getOrNull()?.current?.id != restored.id)
        relaysHold("wss://own2.example" to restored)
        assertEquals(restored.id, shown(copy()).current?.id)
        relaunch()
        relaysHold("wss://third.example" to restored)
        assertEquals("saved", restored.id, shown(copy()).current?.id)
    }

    @Test
    fun `a refused list built on one that turned up goes back to that one`() = runBlocking {
        val restored = refusedRestore()
        relaysHold("wss://own.example" to restored)
        // Built on the restored list, refused before it turned up: signed while both were on their way.
        val later = follows("later", restored.createdAt + 1, x, z)
        feed.listRefused(later.asListCopy(), restored.asListCopy())
        assertEquals(listOf(y), feed.refusedLists.settled(later.asListCopy())!!.tags.filter { it[0] == "p" }.map { it[1] })
        assertEquals(restored.id, shown(copy()).current?.id)
        assertEquals(restored.asListCopy(), feed.refusedLists.settled(later.asListCopy()))
        relaunch()
        assertEquals(restored.asListCopy(), feed.refusedLists.settled(later.asListCopy()))
    }

    @Test
    fun `a list refused for its date doesn't date the next ones ahead`() = runBlocking {
        val real = onRelays!!.asListCopy()
        feed.listRefused(real.copy(tags = listOf(listOf("p", x)), createdAt = now + 86_400), real)
        follow(z)
        val old = copy()
        assertNull(lists.restore(old, shown(old)))
        assertEquals(2, posted.size)
        assertTrue("${posted.map { it.createdAt - now }}", posted.all { it.createdAt < now + 900 })
        // One dated within the relays' limit still counts.
        feed.listRefused(real.copy(tags = listOf(listOf("p", x)), createdAt = now + 600), real)
        assertTrue(posted.last().createdAt < now + 600)
        follow(throwaway())
        assertEquals(now + 601, posted.last().createdAt)
    }

    @Test
    fun `none of 50 refused lists ever counts as real, and the vault's one does`() = runBlocking {
        val real = onRelays!!
        vault += real
        val refused = (1..50).map { follows("r$it", now - 500 + it, x, throwaway()) }
        refused.forEach { vault += it; feed.listRefused(it.asListCopy(), real.asListCopy()) }
        assertEquals("relay", shown(copy()).current?.id)
        relaunch()
        assertEquals("relay", shown(copy()).current?.id)
        assertEquals(emptyList<String>(), refused.filter { !feed.refusedLists.isRefused(it.asListCopy()) }.map { it.id })
        assertEquals(real.asListCopy(), feed.refusedLists.settled(refused.first().asListCopy()))
    }

    @Test
    fun `a list only this app still has is never replaced unseen`() = runBlocking {
        val real = onRelays!!
        relaysHold("wss://third.example" to real)
        outcomes += BroadcastTally.Outcome.REFUSED
        follow(z)
        // That relay took the refused follow over the only copy, and the vault never had it.
        relaysHold("wss://third.example" to posted.single())
        vault.clear()
        steps.clear()
        for (closed in listOf(false, true)) {
            if (closed) relaunch()
            val said = lists.previewNow(copy()).exceptionOrNull()?.message
            assertTrue("$said", said != null && "Nothing was changed" in said && "1 person" in said && "follow someone new, or unfollow someone" in said)
        }
        assertTrue(steps.isEmpty())
        // That very list can be restored: nothing else is replaced.
        assertTrue(lists.previewNow(ListVersion.of(real)).isSuccess)
        // As it says: the next follow publishes it again, even when no relay has any list.
        relaysHold(*emptyArray<Pair<String, NostrEvent>>())
        assertEquals(listOf(y, z), follow(z))
    }

    /**
     * This app alone still has the newest list, [y] and [here]: every relay refused the one built on it, and the vault has
     * neither. The own relays that answer hold [old], from long ago. Building on that would drop [here] unseen.
     */
    private fun onlyOldOnRelays(old: NostrEvent, here: List<String>) {
        val newest = follows("newest", now - 100, y, *here.toTypedArray())
        val refused = follows("refused", now - 50, y, *here.toTypedArray(), x)
        save(now - 100, y, *here.toTypedArray())
        feed.knownContactList = newest.asListCopy()
        feed.listRefused(refused.asListCopy(), newest.asListCopy())
        relaysHold("wss://own.example" to old, "wss://own2.example" to old, "wss://third.example" to refused)
    }

    private val here = List(2) { throwaway() }
    private val longAgo = follows("old", now - 4_000_000, y, throwaway())

    @Test
    fun `a follow doesn't build on a list from long ago this phone never saved`() = runBlocking {
        onlyOldOnRelays(longAgo, here)
        assertEquals(listOf(y) + here + z, follow(z))
    }

    @Test
    fun `nor on one it saved, but dropped after 50 more`() = runBlocking {
        save(longAgo.createdAt, *people(longAgo).toTypedArray())
        for (i in 1..50) save(now - 5000 + i, y, throwaway())
        assertTrue("not kept any more", lists.followCopies(me).none { it.createdAt == longAgo.createdAt })
        onlyOldOnRelays(longAgo, here)
        assertEquals(listOf(y) + here + z, follow(z))
    }

    @Test
    fun `nor on the two old ones that answer while the relay with the newest is down`() = runBlocking {
        onlyOldOnRelays(longAgo, here)
        coEvery { nostr.ownListRelays(any()) } returns listOf("wss://own.example", "wss://own2.example", "wss://down.example")
        assertEquals(listOf(y) + here + z, follow(z))
    }

    @Test
    fun `a nuclear unfollow doesn't build on a list from long ago`() = runBlocking {
        onlyOldOnRelays(longAgo, here)
        val said = lists.unfollowMany(setOf(people(longAgo).last())) {}
        assertTrue("$said", said is ListVersionSave.Outcome.Refused && "This app still has it" in said.message)
        assertTrue(steps.isEmpty())
    }

    @Test
    fun `nor does a merge`() = runBlocking {
        onlyOldOnRelays(longAgo, here)
        vault += follows("older", now - 5_000_000, x)
        lists.load()
        val start = lists.mergeStart(FollowListCopies.key)
        assertFalse(start.checked)
        assertTrue(start.why, "This app still has it" in start.why)
    }

    /** The last real list is ten minutes ahead, and the refused one a day, too far to date the next list after. */
    @Test
    fun `someone just unfollowed doesn't come back with the next follow after two wrong dates`() = runBlocking {
        val (gone, more) = here
        val real = follows("real", now + 600, y, gone)
        save(real.createdAt, y, gone)
        feed.listRefused(follows("refused", now + 86_400, y, gone, x).asListCopy(), real.asListCopy())
        // The relays have an older list with everyone on the last real one, so the unfollow builds on theirs.
        relaysHold("wss://own.example" to follows("older", now - 900, y, gone, more))
        assertTrue(lists.unfollowMany(setOf(gone)) {} is ListVersionSave.Outcome.Saved)
        assertEquals(listOf(y, more), people(posted.last()))
        relaysHold("wss://own.example" to posted.last())
        assertEquals(listOf(y, more, z), follow(z))
        assertTrue("dated after the last real list", posted.first().createdAt > real.createdAt)
    }

    @Test
    fun `a nuclear unfollow every relay refuses says so and changes nothing`() = runBlocking {
        onRelays = follows("relay", now - 1000, y, z)
        feed._followedPubkeys.value = listOf(y, z)
        outcomes += BroadcastTally.Outcome.REFUSED
        var kept: ListVersion? = null
        val said = lists.unfollowMany(setOf(z)) { kept = it }
        assertEquals(ListVersionSave.Outcome.Refused(FollowListCopies.UNFOLLOW_NOT_TAKEN), said)
        assertEquals("relay", kept?.id)
        assertEquals(listOf(y, z), feed.followedPubkeys.value)
        assertEquals("the list before it is the real one", onRelays!!.asListCopy(), feed.refusedLists.settled(posted.single().asListCopy()))
        relaunch()
        assertEquals("not the refused one, which the vault has", "relay", shown(copy()).current?.id)
        // The next one goes out, on the same list.
        assertTrue(lists.unfollowMany(setOf(z)) {} is ListVersionSave.Outcome.Saved)
        assertEquals(listOf(y), people(posted.last()))
        assertEquals(listOf(y), feed.followedPubkeys.value)
    }

    @Test
    fun `a merge of follows every relay refuses says so and changes nothing`() = runBlocking {
        vault += follows("old", now - 3000, x)
        suspend fun merge(): ListVersionSave.Outcome {
            lists.load()
            val start = lists.mergeStart(FollowListCopies.key)
            val rows = ListVersionMerge.buildMerge(start.current, start.versions.filter { it.v.id == "old" }, start.versions).map { it.copy(ticked = true) }
            return lists.saveMerge(FollowListCopies.key, start.current, setOf(me), rows)
        }
        outcomes += BroadcastTally.Outcome.REFUSED
        assertEquals(ListVersionSave.Outcome.Refused(FollowListCopies.MERGE_NOT_TAKEN), merge())
        assertEquals(setOf(x, y), people(posted.single()).toSet())
        assertEquals(listOf(y), feed.followedPubkeys.value)
        assertEquals("the list before it is the real one", onRelays!!.asListCopy(), feed.refusedLists.settled(posted.single().asListCopy()))
        assertTrue(merge() is ListVersionSave.Outcome.Saved)
        assertEquals(setOf(x, y), feed.followedPubkeys.value.toSet())
    }

    @Test
    fun `a follow tapped during a nuclear unfollow waits for it`() = runBlocking {
        onRelays = follows("relay", now - 1000, y, z)
        feed._hasAttemptedContactLoad.value = true
        feed.contactListConfirmed = true
        val answers = LinkedBlockingQueue<(BroadcastTally.Outcome) -> Unit>()
        every { nostr.postEvent(any(), any()) } answers { posted += firstArg<NostrEvent>(); onRelays = firstArg(); answers.put(secondArg()) }
        val cut = async(Dispatchers.IO) { lists.unfollowMany(setOf(z)) {} }
        val answer = withContext(Dispatchers.IO) { answers.poll(5, TimeUnit.SECONDS)!! }
        feed.followUser(x)
        delay(300)
        assertEquals("only the unfollow so far", 1, posted.size)
        answer(BroadcastTally.Outcome.ACCEPTED)
        assertTrue(cut.await() is ListVersionSave.Outcome.Saved)
        withContext(Dispatchers.IO) { answers.poll(5, TimeUnit.SECONDS)!! }(BroadcastTally.Outcome.ACCEPTED)
        assertEquals(listOf(y, x), people(posted.last()))
    }

    /** One way to restore follows, and every way to it goes through the page that says what it replaces. */
    @Test
    fun `the page has no other restore`() {
        val main = File("src/main/java/com/nostrvault")
        assertFalse(File(main, "service/FeedServiceFollow.kt").readText().contains("restoreContactList"))
        val sheet = File(main, "ui/screens/settings/listbackup/ListRestoreDialog.kt").readText()
        for (wired in listOf("shown.newerElsewhere?.let", "FollowListCopies.newerLine(", "ListVersionText.replaces(shown.current", "restoredLine(shown?.current != null)")) {
            assertTrue(wired, wired in sheet)
        }
        val model = File(main, "ui/screens/settings/listbackup/ListBackupViewModel.kt").readText()
        assertTrue("service.previewNow(old, _scan.value.found)" in model)
        assertTrue("if (it != null && !page.isActive) notifications.showError(it)" in model)
        assertTrue("remember(account) { mutableStateOf<Pair<ListVersion, String?>?>(null) }" in File(main, "ui/screens/settings/listbackup/ListVersionsPage.kt").readText())
    }
}
