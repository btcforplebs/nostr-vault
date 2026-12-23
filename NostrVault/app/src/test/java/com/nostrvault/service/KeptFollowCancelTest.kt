package com.nostrvault.service

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.local.DeletedNotesStore
import com.nostrvault.data.model.PostingAccount
import com.nostrvault.relay.HavenConfig
import com.nostrvault.ui.notification.NotificationManager
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.unmockkObject
import io.mockk.verify
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.job
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.TestCoroutineScheduler
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

/**
 * A follow from the Fill your feed guide the person cancelled, or declined in their signer: off the screen, not
 * pending, and in no later list. Anything else that goes wrong still keeps it ([KeptFollow]).
 */
@OptIn(ExperimentalCoroutinesApi::class)
class KeptFollowCancelTest {
    @get:Rule val tmp = TemporaryFolder()

    private val me = "a".repeat(64)
    private val other = "b".repeat(64)
    private val y = "1".repeat(64)
    private val k = "2".repeat(64)
    private val l = "3".repeat(64)
    private val m = "4".repeat(64)
    private val x = "5".repeat(64)

    /** Main's clock: a retry waits on it, not on real seconds. */
    private val clock = TestCoroutineScheduler()
    private val nostr = mockk<NostrService>(relaxed = true)
    private val pills = mockk<NotificationManager>(relaxed = true)
    private lateinit var feed: FeedService
    private val switches = MutableSharedFlow<String>(extraBufferCapacity = 1)
    @Volatile private var active = me
    @Volatile private var relaysAnswer = true
    @Volatile private var onRelays = list(100, y)
    private val posted = CopyOnWriteArrayList<List<String>>()
    private val outcomes = LinkedBlockingQueue<BroadcastTally.Outcome>()

    /** One prompt in the signer. */
    private inner class Ask(val event: NostrEvent) {
        val answer = CompletableDeferred<Result<NostrEvent?>>()
        val people get() = people(event)
        fun sign() = answer.complete(Result.success(event))
        fun fail(why: Throwable) = answer.complete(Result.failure(why))
        /** No answer: the signer gave nothing back. */
        fun nothing() = answer.complete(Result.success(null))
    }

    private val asks = LinkedBlockingQueue<Ask>()

    private fun list(at: Long, vararg who: String, by: String = me) =
        NostrEvent("list$at", by, at, 3, who.map { listOf("p", it) }, "", "sig")

    private fun people(e: NostrEvent) = e.tags.filter { it[0] == "p" }.map { it[1] }

    @Before
    fun setUp() {
        Dispatchers.setMain(UnconfinedTestDispatcher(clock))
        val deleted = DeletedNotesStore(tmp.root)
        mockkObject(DeletedNotesStore.Companion)
        every { DeletedNotesStore.shared } returns deleted
        val store = mockk<ConfigStore>(relaxed = true) {
            every { config } returns MutableStateFlow(HavenConfig(ownerHexKey = "e".repeat(64)))
            every { activeAccountHexPubkey } returns MutableStateFlow(me)
            every { accountSwitches } returns switches
        }
        every { nostr.configStore } returns store
        every { nostr.activeHexPubkey } answers { active }
        every { nostr.lockPostingAccount() } answers { PostingAccount.Lock(npub = "npub1me", hex = active) }
        every { nostr.profiles } returns MutableStateFlow(emptyMap())
        val own = listOf("wss://one", "wss://two")
        coEvery { nostr.ownListRelays(any()) } returns own
        coEvery { nostr.lookupNewestReplaceable(3, any(), any(), any(), any()) } answers {
            if (relaysAnswer) NostrService.ReplaceableLookup(onRelays, 2, 2, own.toSet(), from = setOf("wss://one"))
            else NostrService.ReplaceableLookup(null, asked = 2, answered = 0)
        }
        coEvery { nostr.signEventAsync(3, any(), any(), any(), any(), any(), any(), any(), any()) } coAnswers {
            val at = maxOf(System.currentTimeMillis() / 1000, arg<Long>(7))
            val ask = Ask(NostrEvent("signed$at", active, at, 3, thirdArg(), secondArg(), "sig"))
            asks.put(ask)
            ask.answer.await().getOrThrow()
        }
        every { nostr.postEvent(any(), any()) } answers {
            val event = firstArg<NostrEvent>()
            val outcome = outcomes.poll() ?: BroadcastTally.Outcome.ACCEPTED
            if (outcome == BroadcastTally.Outcome.ACCEPTED) onRelays = event
            posted += people(event)
            secondArg<((BroadcastTally.Outcome) -> Unit)?>()?.invoke(outcome)
        }
        feed = FeedService(
            appContext = mockk(relaxed = true) { every { filesDir } returns tmp.root },
            configStore = store,
            nostrService = nostr,
            feedFilterEngine = mockk(relaxed = true),
            engagementTracker = mockk(relaxed = true),
            blobNoteIndexStore = mockk(relaxed = true),
            contactManager = ContactManager,
            imageLoader = mockk(relaxed = true),
            notificationManager = pills,
            followingBackupService = mockk(relaxed = true),
            lookupPool = mockk(relaxed = true),
            discoveryReach = mockk(relaxed = true) { every { admitted } returns com.nostrvault.data.model.DiscoveryReach.Admitted.NONE },
        )
        feed._followedPubkeys.value = listOf(y)
        feed._hasAttemptedContactLoad.value = true
        feed.contactListConfirmed = true
    }

    @After
    fun tearDown() {
        // A prompt left open would hold the scope.
        generateSequence { asks.poll() }.forEach { it.nothing() }
        runBlocking { feed.scope.coroutineContext.job.cancelAndJoin() }
        unmockkObject(DeletedNotesStore.Companion)
        Dispatchers.resetMain()
    }

    private val shown get() = feed.followedPubkeys.value

    private fun nextAsk(): Ask = asks.poll(5, TimeUnit.SECONDS) ?: throw AssertionError("the signer wasn't asked")

    private fun waitFor(what: String, ok: () -> Boolean) {
        val end = System.currentTimeMillis() + 5_000
        while (!ok()) {
            if (System.currentTimeMillis() > end) throw AssertionError("$what: shown ${names(shown)}, pending ${names(feed.keptFollowsPending.keys)}, posted ${posted.map(::names)}")
            Thread.sleep(10)
        }
    }

    private fun names(who: Collection<String>) = who.map { it.take(1) }

    /** Every edit is over, its last step on the main thread too. */
    private fun settle() {
        waitFor("still ${feed.contactEditsInFlight.get()} edits on their way") { feed.contactEditsInFlight.get() == 0 }
        Thread.sleep(150)
    }

    private fun guideFollow(who: String) = assertTrue(feed.followUser(who, keep = true).isSuccess)

    /** The wait before the next try passes; not the one after it. */
    private fun retry(attempt: Int = 1) {
        settle()
        clock.advanceTimeBy(KeptFollow.delayMs(attempt) + 1)
    }

    /** [who] is neither shown nor pending, no list names them after another follow, and following them again works. */
    private fun assertGone(who: String) {
        settle()
        assertFalse("still shown", who in shown)
        assertFalse("still pending", feed.keptFollowsPending.containsKey(who))
        clock.advanceTimeBy(120_000)
        Thread.sleep(150)
        assertNull("asked again by itself", asks.poll())
        feed.followUser(x)
        val next = nextAsk()
        assertFalse("the next follow carries them", who in next.people)
        next.sign()
        waitFor("the next follow isn't out") { posted.lastOrNull()?.contains(x) == true }
        settle()
        assertFalse(who in shown)
        guideFollow(who)
        assertTrue(who in shown)
        nextAsk().sign()
        waitFor("following again isn't out") { who in posted.last() }
        settle()
        assertEquals(listOf(y, x, who), shown)
        assertTrue(feed.keptFollowsPending.isEmpty())
    }

    // 1: the person said no

    @Test
    fun `a cancelled guide follow is gone`() {
        guideFollow(k)
        assertEquals(listOf(y, k), shown)
        nextAsk().fail(NIP46SignError.Cancelled())
        assertGone(k)
    }

    @Test
    fun `one declined in the signer is gone`() {
        guideFollow(k)
        nextAsk().fail(NIP46SignError.Rejected("no"))
        assertGone(k)
    }

    @Test
    fun `cancelled on a retry it is gone too`() {
        guideFollow(k)
        nextAsk().nothing()
        retry()
        nextAsk().nothing()
        retry(2)
        assertTrue(k in shown)
        nextAsk().fail(NIP46SignError.Cancelled())
        assertGone(k)
    }

    @Test
    fun `the pill says it wasn't followed`() {
        guideFollow(k)
        nextAsk().fail(NIP46SignError.Cancelled())
        settle()
        verify(exactly = 1) { pills.followPublishFailed(listOf(k), any(), followFailedMessage(true, FollowPublishFailure.SignerSaidNo)) }
    }

    @Test
    fun `one a reload hid, followed again outside the guide and cancelled there, is gone too`() {
        guideFollow(k)
        nextAsk().nothing()
        settle()
        feed._followedPubkeys.value = listOf(y)
        feed.followUser(k)
        nextAsk().fail(NIP46SignError.Cancelled())
        assertGone(k)
    }

    // 2: anything else keeps it

    private fun assertKeptThenOut() {
        settle()
        assertEquals(listOf(y, k), shown)
        assertEquals(me, feed.keptFollowsPending[k])
        retry()
        nextAsk().sign()
        waitFor("the retry isn't out") { posted.lastOrNull() == listOf(y, k) && feed.keptFollowsPending.isEmpty() }
        settle()
        assertEquals(listOf(y, k), shown)
        verify(exactly = 0) { pills.followPublishFailed(any(), any(), any()) }
    }

    @Test
    fun `a signer that doesn't answer keeps it`() {
        guideFollow(k)
        nextAsk().fail(NIP46SignError.NoAnswer(600))
        assertKeptThenOut()
    }

    /** What Amber closed or killed without a reply ends in (RESULT_CANCELED), so no clear no. */
    @Test
    fun `Amber closed without a reply keeps it`() {
        guideFollow(k)
        nextAsk().fail(SignerRejectedException())
        assertKeptThenOut()
    }

    @Test
    fun `a signer that fails keeps it`() {
        guideFollow(k)
        nextAsk().fail(IllegalStateException("Amber signer failed"))
        assertKeptThenOut()
    }

    @Test
    fun `relays that don't answer keep it`() {
        relaysAnswer = false
        guideFollow(k)
        settle()
        relaysAnswer = true
        assertKeptThenOut()
    }

    @Test
    fun `relays that refuse keep it`() {
        outcomes += BroadcastTally.Outcome.REFUSED
        guideFollow(k)
        nextAsk().sign()
        waitFor("not sent") { posted.size == 1 }
        assertKeptThenOut()
    }

    // 3: only that one, and no rollback brings it back

    @Test
    fun `with three waiting only the cancelled one goes`() {
        guideFollow(k)
        guideFollow(l)
        guideFollow(m)
        val first = nextAsk()
        assertEquals(listOf(y, k, l, m), shown)
        first.fail(NIP46SignError.Cancelled())
        val second = nextAsk()
        assertEquals("the one behind it carries it", listOf(y, l, m), second.people)
        waitFor("still shown") { shown == listOf(y, l, m) }
        second.sign()
        waitFor("not out") { posted.lastOrNull() == listOf(y, l, m) }
        settle()
        assertEquals(listOf(y, l, m), shown)
        assertTrue(feed.keptFollowsPending.isEmpty())
    }

    @Test
    fun `cancelling the last one keeps the ones before it waiting`() {
        guideFollow(k)
        guideFollow(l)
        nextAsk().nothing()
        nextAsk().fail(NIP46SignError.Cancelled())
        settle()
        assertEquals(listOf(y, k), shown)
        assertEquals(setOf(k), feed.keptFollowsPending.keys.toSet())
        retry()
        nextAsk().sign()
        waitFor("not out") { posted.lastOrNull() == listOf(y, k) }
    }

    @Test
    fun `someone loaded onto the list meanwhile stays`() {
        guideFollow(k)
        val ask = nextAsk()
        feed._followedPubkeys.value = listOf(y, m, k)
        ask.fail(NIP46SignError.Cancelled())
        settle()
        assertEquals(listOf(y, m), shown)
    }

    /** [x] is tapped with [k]'s prompt open, so its rollback names [k]; [k] is cancelled, then [x] fails. */
    private fun otherFollowFailsAfterTheCancel(fail: (Ask) -> Unit) {
        guideFollow(k)
        val ask = nextAsk()
        feed.followUser(x)
        assertEquals(listOf(y, k, x), shown)
        ask.fail(NIP46SignError.Cancelled())
        val other = nextAsk()
        assertEquals(listOf(y, x), other.people)
        waitFor("still shown") { shown == listOf(y, x) }
        fail(other)
        waitFor("not back to the real list") { shown == listOf(y) }
        settle()
        assertEquals(listOf(y), shown)
    }

    @Test
    fun `a later follow that isn't signed doesn't bring it back`() = otherFollowFailsAfterTheCancel { it.nothing() }

    @Test
    fun `nor one every relay refuses`() {
        outcomes += BroadcastTally.Outcome.REFUSED
        otherFollowFailsAfterTheCancel { it.sign() }
    }

    @Test
    fun `nor its own unfollow, tapped before the cancel`() {
        guideFollow(k)
        val ask = nextAsk()
        feed.unfollowUser(k)
        relaysAnswer = false
        ask.fail(NIP46SignError.Cancelled())
        settle()
        assertEquals(listOf(y), shown)
        assertTrue(feed.keptFollowsPending.isEmpty())
    }

    @Test
    fun `an old prompt cancelled doesn't drop someone followed again since`() {
        guideFollow(k)
        val old = nextAsk()
        feed.unfollowUser(k)
        guideFollow(k)
        old.fail(NIP46SignError.Cancelled())
        val again = nextAsk()
        assertEquals(listOf(y, k), again.people)
        assertTrue(k in shown)
        // Still a guide follow: the unfollow's list carries it, then its own, and with no answer it is tried again.
        again.nothing()
        nextAsk().nothing()
        retry()
        nextAsk().sign()
        waitFor("not out") { posted.lastOrNull() == listOf(y, k) }
        settle()
        assertEquals(listOf(y, k), shown)
    }

    @Test
    fun `nor someone followed again outside the guide`() {
        guideFollow(k)
        val old = nextAsk()
        feed.unfollowUser(k)
        feed.followUser(k)
        old.fail(NIP46SignError.Cancelled())
        val again = nextAsk()
        Thread.sleep(150)
        assertEquals(listOf(y, k), shown)
        again.sign()
        waitFor("not out") { posted.lastOrNull() == listOf(y, k) }
        settle()
        assertEquals(listOf(y, k), shown)
    }

    // A plain follow of someone a reload hid while their guide follow still waits

    private fun hidByAReload(vararg left: String) { feed._followedPubkeys.value = left.toList() }

    /** The guide's tries go on, or they would sit in the next list without the person knowing (Tron, #4168). */
    @Test
    fun `a plain follow with no answer leaves the guide's retry running`() {
        guideFollow(k)
        nextAsk().nothing()
        settle()
        hidByAReload(y)
        feed.followUser(k)
        nextAsk().nothing()
        settle()
        assertEquals(me, feed.keptFollowsPending[k])
        retry()
        val again = nextAsk()
        assertTrue(k in again.people)
        again.sign()
        waitFor("the retry isn't out") { posted.lastOrNull() == listOf(y, k) && feed.keptFollowsPending.isEmpty() }
    }

    @Test
    fun `a plain follow cancelled with a guide try waiting behind it is gone too`() {
        guideFollow(k)
        nextAsk().nothing()
        settle()
        hidByAReload(y)
        feed.followUser(k)
        val plain = nextAsk()
        clock.advanceTimeBy(KeptFollow.delayMs(1) + 1)
        plain.fail(NIP46SignError.Cancelled())
        assertGone(k)
    }

    @Test
    fun `an old guide prompt cancelled doesn't undo a plain follow made since`() {
        guideFollow(k)
        val old = nextAsk()
        hidByAReload(y)
        feed.followUser(k)
        old.fail(NIP46SignError.Cancelled())
        val again = nextAsk()
        Thread.sleep(150)
        assertEquals(listOf(y, k), shown)
        again.sign()
        waitFor("not out") { posted.lastOrNull() == listOf(y, k) }
        settle()
        assertEquals(listOf(y, k), shown)
        assertTrue(feed.keptFollowsPending.isEmpty())
    }

    @Test
    fun `and with no answer to that plain follow the guide's is still tried again`() {
        guideFollow(k)
        val old = nextAsk()
        hidByAReload(y)
        feed.followUser(k)
        old.fail(NIP46SignError.Cancelled())
        nextAsk().nothing()
        retry()
        nextAsk().sign()
        waitFor("the retry isn't out") { posted.lastOrNull() == listOf(y, k) && feed.keptFollowsPending.isEmpty() }
    }

    @Test
    fun `a plain follow cancelled doesn't drop a guide follow tapped after it`() {
        guideFollow(k)
        nextAsk().nothing()
        settle()
        hidByAReload(y)
        feed.followUser(k)
        val plain = nextAsk()
        hidByAReload(y)
        guideFollow(k)
        plain.fail(NIP46SignError.Cancelled())
        assertTrue(k in nextAsk().also { it.nothing() }.people)
        settle()
        assertEquals(me, feed.keptFollowsPending[k])
    }

    // 4: never someone on the real list, or another account's

    @Test
    fun `someone followed in another app meanwhile stays`() {
        guideFollow(k)
        val ask = nextAsk()
        // The feed's own reload finds the other app's list while the prompt is open.
        val newest = list(System.currentTimeMillis() / 1000, y, k)
        onRelays = newest
        feed.knownContactList = newest.asListCopy()
        ask.fail(NIP46SignError.Cancelled())
        settle()
        assertEquals(listOf(y, k), shown)
        assertTrue(feed.keptFollowsPending.isEmpty())
        feed.followUser(x)
        val next = nextAsk()
        assertEquals(listOf(y, k, x), next.people)
        next.nothing()
        waitFor("not back to the real list") { shown == listOf(y, k) }
    }

    @Test
    fun `nor does a rollback drop someone followed in another app after the cancel`() {
        guideFollow(k)
        nextAsk().fail(NIP46SignError.Cancelled())
        settle()
        val newest = list(System.currentTimeMillis() / 1000, y, k)
        onRelays = newest
        feed.knownContactList = newest.asListCopy()
        feed._followedPubkeys.value = listOf(y, k)
        feed.followUser(x)
        nextAsk().nothing()
        waitFor("not back to the real list") { shown == listOf(y, k) }
        settle()
        assertEquals(listOf(y, k), shown)
    }

    @Test
    fun `after an account switch nobody is dropped`() {
        guideFollow(k)
        val ask = nextAsk()
        active = other
        feed._followedPubkeys.value = listOf(k, m)
        ask.fail(NIP46SignError.Cancelled())
        settle()
        assertEquals(listOf(k, m), shown)
        verify(exactly = 0) { pills.followPublishFailed(any(), any(), any()) }
    }

    @Test
    fun `a switch forgets who was cancelled, not who is waiting`() {
        guideFollow(k)
        nextAsk().fail(NIP46SignError.Cancelled())
        guideFollow(l)
        nextAsk().nothing()
        settle()
        assertEquals(setOf(k), feed.keptFollowTaps.cancelled(me))
        assertTrue(feed.keptFollowTaps.cancelled(other).isEmpty())
        switches.tryEmit(other)
        waitFor("still remembered") { feed.keptFollowTaps.cancelled(me).isEmpty() }
        assertEquals(setOf(l), feed.keptFollowsPending.keys.toSet())
        retry()
        nextAsk().sign()
        waitFor("the one waiting isn't out") { posted.lastOrNull() == listOf(y, l) }
    }

    @Test
    fun `a switch that ends the prompt is no cancel`() {
        guideFollow(k)
        val ask = nextAsk()
        active = other
        feed._followedPubkeys.value = listOf(k, m)
        ask.fail(PostingAccount.AccountChangedException())
        settle()
        assertEquals(listOf(k, m), shown)
        assertEquals(me, feed.keptFollowsPending[k])
    }
}
