package com.nostrvault.service

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.local.DeletedNotesStore
import com.nostrvault.data.local.EngagementTracker
import com.nostrvault.data.model.FeedMode
import com.nostrvault.data.model.FeedNote
import com.nostrvault.relay.HavenConfig
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.unmockkObject
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/**
 * The mode cache through a real [FeedService]: [modeCacheKey],
 * [captureModeCache] and [restoreModeCache] keep each account's feeds apart.
 * Main is a test dispatcher that is never advanced, so the service's startup
 * collectors stay parked and only the cache code runs.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class FeedServiceModeCacheTest {
    private fun note(id: String, at: Long) = FeedNote.fromEvent(id.padEnd(64, '0'), "a".repeat(64), id, emptyList(), at, 1)

    @get:Rule val tmp = TemporaryFolder()

    private var account = "alice"
    private lateinit var feed: FeedService

    @Before
    fun setUp() {
        val testMain = StandardTestDispatcher()
        Dispatchers.setMain(testMain)
        // The services run on the test dispatcher itself: a resume after resetMain lands there, not on an unset Main.
        ServiceDispatchers.testWork = testMain
        // restoreModeCache drops deleted posts; none are deleted here. The
        // process-wide store is stubbed, never replaced, so no other test sees it.
        val deleted = DeletedNotesStore(tmp.root)
        mockkObject(DeletedNotesStore.Companion)
        every { DeletedNotesStore.shared } returns deleted
        val nostr = mockk<NostrService>(relaxed = true)
        every { nostr.activeHexPubkey } answers { account }
        feed = FeedService(
            appContext = mockk(relaxed = true),
            configStore = mockk<ConfigStore>(relaxed = true) {
                every { config } returns MutableStateFlow(HavenConfig())
            },
            nostrService = nostr,
            feedFilterEngine = mockk(relaxed = true),
            engagementTracker = mockk(relaxed = true),
            blobNoteIndexStore = mockk(relaxed = true),
            contactManager = mockk(relaxed = true),
            imageLoader = mockk(relaxed = true),
            notificationManager = mockk(relaxed = true),
            followingBackupService = mockk(relaxed = true),
            lookupPool = mockk(relaxed = true),
            discoveryReach = mockk(relaxed = true) { every { admitted } returns com.nostrvault.data.model.DiscoveryReach.Admitted.NONE },
        )
    }

    @After
    fun tearDown() {
        unmockkObject(DeletedNotesStore.Companion)
        ServiceDispatchers.reset()
        Dispatchers.resetMain()
    }

    private fun showFeed(vararg notes: FeedNote) {
        feed._notes.value = notes.toList()
        feed._filteredNotes.value = notes.toList()
    }

    @Test
    fun `the key carries the active account`() {
        val alice = feed.modeCacheKey(FeedMode.FOLLOWING)
        account = "bob"
        assertEquals("bob|FOLLOWING", feed.modeCacheKey(FeedMode.FOLLOWING))
        assertEquals("alice|FOLLOWING", alice)
    }

    @Test
    fun `a feed captured under one account is not restored under another`() {
        showFeed(note("a1", 2), note("a2", 1))
        feed.captureModeCache(FeedMode.FOLLOWING)
        feed._notes.value = emptyList()

        account = "bob"
        assertNull(feed.restoreModeCache(FeedMode.FOLLOWING))
        assertEquals(emptyList<FeedNote>(), feed._notes.value)

        account = "alice"
        assertNotNull(feed.restoreModeCache(FeedMode.FOLLOWING))
        assertEquals(listOf("a1", "a2").map { it.padEnd(64, '0') }, feed._notes.value.map { it.id })
    }

    @Test
    fun `each account gets back its own feed`() {
        showFeed(note("a1", 1))
        feed.captureModeCache(FeedMode.GLOBAL)
        account = "bob"
        // The list is bob's from here (clearInMemoryFeedState does this on a real switch).
        feed.notesAccount = "bob"
        showFeed(note("b1", 1))
        feed.captureModeCache(FeedMode.GLOBAL)

        account = "alice"
        feed.notesAccount = "alice"
        feed.restoreModeCache(FeedMode.GLOBAL)
        assertEquals(listOf("a1".padEnd(64, '0')), feed._notes.value.map { it.id })
        account = "bob"
        feed.restoreModeCache(FeedMode.GLOBAL)
        assertEquals(listOf("b1".padEnd(64, '0')), feed._notes.value.map { it.id })
    }

    @Test
    fun `notes still waiting to flush are thrown away by the reset`() {
        // Alice's note is in the buffer when the switch to bob lands.
        feed.accumulator.addNote(note("a1", 1))
        feed.accumulator.addReaction(EngagementTracker.ReactionEvent("a1".padEnd(64, '0'), "x", "r", "+"))
        account = "bob"
        feed.clearInMemoryFeedState()
        val left = feed.accumulator.drain()
        assertEquals(emptyList<FeedNote>(), left.notes)
        assertEquals(0, left.reactions.size)
    }

    @Test
    fun `an event from a socket opened before the reset never reaches the list`() {
        val now = System.currentTimeMillis() / 1000 - 10
        fun event(id: String) =
            """["EVENT","feed-following",{"id":"${id.padEnd(64, '0')}","pubkey":"${"c".repeat(64)}","kind":1,"created_at":$now,"tags":[],"content":"hello from $id","sig":"00"}]"""
        val before = feed.feedEpoch
        // Alice's primary REQ is still streaming when the switch to bob lands.
        account = "bob"
        feed.clearInMemoryFeedState()
        feed.processAccumulatorMessage(event("a1"), "wss://relay.example", before)
        assertEquals(emptyList<FeedNote>(), feed.accumulator.drain().notes)
        // A socket opened after the reset (bob's) is taken.
        feed.processAccumulatorMessage(event("b1"), "wss://relay.example", feed.feedEpoch)
        assertEquals(listOf("b1".padEnd(64, '0')), feed.accumulator.drain().notes.map { it.id })
    }

    @Test
    fun `the old account's list is not filed under the new one before the reset`() {
        showFeed(note("a1", 1))
        feed.captureModeCache(FeedMode.DISCOVERY)
        // The pubkey flips to bob; clearInMemoryFeedState has not run yet.
        account = "bob"
        feed.captureModeCache(FeedMode.GLOBAL)
        assertNull(feed.restoreModeCache(FeedMode.GLOBAL))
        // Once the reset has run, bob's own list is filed again.
        feed.clearInMemoryFeedState()
        showFeed(note("b1", 1))
        feed.captureModeCache(FeedMode.GLOBAL)
        feed.restoreModeCache(FeedMode.GLOBAL)
        assertEquals(listOf("b1".padEnd(64, '0')), feed._notes.value.map { it.id })
    }

    @Test
    fun `an account switch reset drops the old account's feeds`() {
        showFeed(note("a1", 1))
        feed.captureModeCache(FeedMode.FOLLOWING)
        feed.clearInMemoryFeedState()
        assertNull(feed.restoreModeCache(FeedMode.FOLLOWING))
    }

    // Underrated parity (iOS storeDvmResult / showingOld).

    @Test
    fun `a local DVM result that lands after you left is filed for the next visit`() {
        val ranked = listOf(note("u1", 1), note("u2", 2))
        val scores = ranked.associate { it.id to 1.0 }
        feed.storeDvmResult(FeedMode.UNDERRATED, ranked, scores)
        assertNotNull(feed.restoreModeCache(FeedMode.UNDERRATED))
        assertEquals(ranked.map { it.id }, feed._notes.value.map { it.id })
        assertEquals(scores, feed._popularNoteScores.value)
        // An empty one files nothing.
        feed.storeDvmResult(FeedMode.POPULAR, emptyList(), emptyMap())
        assertNull(feed.restoreModeCache(FeedMode.POPULAR))
    }

    @Test
    fun `only a feed's own restored list counts as showing, so an empty answer keeps just that one`() {
        feed.storeDvmResult(FeedMode.UNDERRATED, listOf(note("u1", 1)), mapOf("u1".padEnd(64, '0') to 1.0))
        feed.restoreModeCache(FeedMode.UNDERRATED)
        assertEquals(feed.modeCacheKey(FeedMode.UNDERRATED), feed.dvmShownKey)
        // Popular with no cache: the list left on screen is Underrated's, not Popular's.
        assertNull(feed.restoreModeCache(FeedMode.POPULAR))
        assertNull(feed.dvmShownKey)
        // Another account's key never matches.
        feed.restoreModeCache(FeedMode.UNDERRATED)
        account = "bob"
        assertEquals(false, feed.dvmShownKey == feed.modeCacheKey(FeedMode.UNDERRATED))
    }
}
