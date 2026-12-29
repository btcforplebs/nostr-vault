package com.nostrvault.service

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.DiscoveryReach
import com.nostrvault.data.model.FeedMode
import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.FeedThreadGrouping
import com.nostrvault.data.model.FeedThreadMemo
import com.nostrvault.data.model.MediaFeedMode
import com.nostrvault.data.model.MutedThings
import com.nostrvault.data.model.PollStatusFilter
import com.nostrvault.data.model.PopularFilter
import com.nostrvault.relay.HavenConfig
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * The New Posts pill's number is what a tap adds to the feed and view on
 * screen (Logen 2026-12-29). Each test counts first, then taps, and compares
 * with the rows (or thread cards) that really came in.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class NewPostsPillCountTest {
    private val follow = "f".repeat(64)
    private val webPerson = "b".repeat(64)
    private val stranger = "5".repeat(64)
    private val config = MutableStateFlow(HavenConfig())
    private lateinit var feed: FeedService
    private val threaded = MutableStateFlow(false)
    private var nextId = 1
    private val now = System.currentTimeMillis() / 1000

    @Before
    fun setUp() {
        Dispatchers.setMain(StandardTestDispatcher())
        feed = FeedService(
            appContext = mockk(relaxed = true),
            configStore = mockk<ConfigStore>(relaxed = true) {
                every { config } returns this@NewPostsPillCountTest.config
                every { update(any()) } answers {
                    val c = this@NewPostsPillCountTest.config
                    c.value = firstArg<(HavenConfig) -> HavenConfig>()(c.value)
                }
            },
            nostrService = mockk(relaxed = true),
            feedFilterEngine = FeedFilterEngine,
            engagementTracker = mockk(relaxed = true),
            blobNoteIndexStore = mockk(relaxed = true),
            contactManager = mockk(relaxed = true),
            imageLoader = mockk(relaxed = true),
            notificationManager = mockk(relaxed = true),
            followingBackupService = mockk(relaxed = true),
            lookupPool = mockk(relaxed = true),
            discoveryReach = mockk(relaxed = true) { every { admitted } returns DiscoveryReach.Admitted.NONE },
        )
        feed._followedPubkeys.value = listOf(follow)
        feed._wotPubkeys.value = setOf(follow, webPerson)
        config.value = HavenConfig(
            showReposts = true, showReplies = true,
            mutedPerAccount = mapOf(HavenConfig().activeOrOwnerNpub() to MutedThings(hashtags = listOf("spoilers"))),
        )
    }

    @After
    fun tearDown() = Dispatchers.resetMain()

    // ── Notes ────────────────────────────────────────────────────

    private fun note(
        by: String, text: String = "Good morning", tags: List<List<String>> = emptyList(), kind: Int = 1, ageSecs: Long = 0,
    ) = FeedNote.fromEvent((nextId++).toString().padStart(64, '0'), by, text, tags, now - ageSecs, kind)

    private fun replyTo(root: FeedNote, by: String = follow) =
        note(by, "I agree", listOf(listOf("e", root.id, "", "root")), ageSecs = 5)

    private fun article(by: String, recipe: Boolean = false) = note(
        by, (1..80).joinToString(" ") { "word$it" },
        listOf(listOf("title", "Soup"), listOf("d", "soup")) + if (recipe) listOf(listOf("t", "zapcooking")) else emptyList(),
        FeedNote.fromEvent("0".repeat(64), by, "", emptyList(), now, 30023).kind,
    )

    private fun poll(by: String, closed: Boolean) = note(
        by, "Tea or coffee?",
        listOf(listOf("option", "a", "Tea"), listOf("option", "b", "Coffee"),
            listOf("endsAt", (if (closed) now - 100 else now + 9_000).toString())),
        1068,
    )

    /** One of everything a relay can send, from a follow, someone in the web and a stranger. */
    private fun everything(): List<FeedNote> = listOf(follow, webPerson, stranger).flatMap { who ->
        listOf(
            note(who),
            note(who, "look https://example.com/cat$nextId.jpg"),
            note(who, "the ending https://example.com/end$nextId.jpg", listOf(listOf("t", "spoilers"))),
            note(who, "", listOf(listOf("e", "9".repeat(64)), listOf("p", stranger)), kind = 6),
            article(who), article(who, recipe = true),
            poll(who, closed = false), poll(who, closed = true),
        )
    }

    // ── What the screen shows ────────────────────────────────────

    private fun rows(threaded: Boolean): Set<String> {
        feed.doRecomputeFilteredNotes()
        if (feed._feedMode.value == FeedMode.MEDIA) return feed.filteredMediaNotes.value.mapTo(HashSet()) { it.id }
        val notes = feed.filteredNotes.value
        val mutes = feed.feedMuteCheck()
        // A bare repost of a muted post is drawn as nothing (FeedNoteList, FeedFullNoteRow).
        fun drawn(n: FeedNote) = !(n.isBareRepost && feed.parentNotesCache.value[n.repostedEventId]?.let(mutes::hides) == true)
        if (!threaded) return notes.filter(::drawn).mapTo(HashSet()) { it.id }
        return FeedThreadGrouping.withoutBlocked(
            FeedThreadGrouping.build(notes) { id -> feed.findNote(id)?.takeIf { !mutes.hides(it) } }, emptySet(), mutes::hides,
        ) { feed.findNote(it) }
            .filterNot { t -> t.entries.size == 1 && t.root?.let { !drawn(it) } == true }
            .mapTo(HashSet()) { it.rootId }
    }

    private fun assertPillIsWhatATapAdds(name: String, threaded: Boolean) {
        val before = rows(threaded)
        val count = pill(threaded)
        feed.applyPendingNotes()
        assertEquals(name, (rows(threaded) - before).size, count)
    }

    private val noteFeeds = listOf(
        FeedMode.FOLLOWING, FeedMode.DISCOVERY, FeedMode.GLOBAL, FeedMode.POPULAR, FeedMode.CATCH_UP, FeedMode.UNDERRATED,
        FeedMode.MEDIA, FeedMode.ARTICLES, FeedMode.RECIPES, FeedMode.POLLS,
    )
    private val threadFeeds = noteFeeds.take(6)

    private fun everyFeedAndView(check: (String, Boolean) -> Unit) {
        for (mode in noteFeeds) for (scope in MediaFeedMode.entries) for (threaded in listOf(false, true)) {
            if (threaded && mode !in threadFeeds) continue
            feed._feedMode.value = mode
            feed._mediaFeedMode.value = scope
            feed._articlesFeedMode.value = scope
            feed._recipesFeedMode.value = scope
            feed._pollsFeedMode.value = scope
            check("$mode $scope ${if (threaded) "threaded" else "expanded"}", threaded)
        }
    }

    // ── The rule ─────────────────────────────────────────────────

    @Test fun `every feed and view - one of everything`() {
        val wrong = mutableListOf<String>()
        everyFeedAndView { name, threaded ->
            feed._notes.value = listOf(note(follow, ageSecs = 600))
            feed._pendingNotes.value = everything()
            runCatching { assertPillIsWhatATapAdds(name, threaded) }.onFailure { wrong += it.message.orEmpty() }
        }
        assertEquals("", wrong.joinToString("\n"))
    }

    @Test fun `every feed and view - switches off, one of everything`() {
        config.value = config.value.copy(showReposts = false, showReplies = false)
        `every feed and view - one of everything`()
    }

    @Test fun `every feed and view - a post already showing`() {
        val wrong = mutableListOf<String>()
        everyFeedAndView { name, threaded ->
            val all = everything()
            feed._notes.value = all
            feed._pendingNotes.value = all
            runCatching { assertPillIsWhatATapAdds(name, threaded) }.onFailure { wrong += it.message.orEmpty() }
        }
        assertEquals("", wrong.joinToString("\n"))
    }

    @Test fun `following right after another feed counts follows only`() {
        feed._feedMode.value = FeedMode.GLOBAL
        feed._notes.value = listOf(note(follow, ageSecs = 600))
        feed._pendingNotes.value = everything()
        // No follows during the switch: the relay planning behind it needs a real NostrService.
        feed._followedPubkeys.value = emptyList()
        feed.switchFeedMode(FeedMode.FOLLOWING)
        feed._followedPubkeys.value = listOf(follow)
        assertEquals("the old feed's posts are gone", 0, pill(false))
        // What Global's connection still had in flight lands after the switch.
        feed._pendingNotes.value = listOf(note(stranger), note(webPerson), note(follow))
        assertPillIsWhatATapAdds("late Global posts", threaded = false)
    }

    @Test fun `a waiting post whose thread card is showing`() {
        feed._feedMode.value = FeedMode.FOLLOWING
        val root = note(follow)
        feed._notes.value = listOf(replyTo(root), note(follow, ageSecs = 600))
        // Its reply pulled it in as the card's start.
        feed._parentNotesCache.value = mapOf(root.id to root)
        feed._pendingNotes.value = listOf(root, note(follow))
        feed.doRecomputeFilteredNotes()
        assertEquals(1, pill(threaded = true))
        assertEquals("the plain list does get both", 2, pill(threaded = false))
        assertPillIsWhatATapAdds("threaded", threaded = true)
    }

    @Test fun `a waiting post whose card still says loading`() {
        feed._feedMode.value = FeedMode.FOLLOWING
        val root = note(follow)
        feed._notes.value = listOf(replyTo(root))
        feed.doRecomputeFilteredNotes()
        feed._pendingNotes.value = listOf(root)
        assertEquals(0, pill(threaded = true))
        assertPillIsWhatATapAdds("threaded", threaded = true)
    }

    @Test fun `a bare repost of a muted post`() {
        feed._feedMode.value = FeedMode.FOLLOWING
        val muted = note(stranger, "the ending", listOf(listOf("t", "spoilers")))
        feed._parentNotesCache.value = mapOf(muted.id to muted)
        for (threaded in listOf(false, true)) {
            feed._notes.value = listOf(note(follow, ageSecs = 600))
            feed._pendingNotes.value = listOf(note(follow, "", listOf(listOf("e", muted.id)), kind = 6))
            assertPillIsWhatATapAdds("threaded=$threaded", threaded)
        }
    }

    @Test fun `media following nobody`() {
        feed._feedMode.value = FeedMode.MEDIA
        feed._mediaFeedMode.value = MediaFeedMode.FOLLOWING
        feed._followedPubkeys.value = emptyList()
        feed._notes.value = listOf(note(stranger, ageSecs = 600))
        feed._pendingNotes.value = everything()
        assertPillIsWhatATapAdds("media", threaded = false)
    }

    @Test fun `underrated past its first page`() {
        feed._feedMode.value = FeedMode.UNDERRATED
        val page = List(60) { note(webPerson, "Post $it", ageSecs = 600) }
        feed._notes.value = page
        feed._popularNoteScores.value = page.associate { it.id to 5.0 }
        for (threaded in listOf(false, true)) {
            feed._pendingNotes.value = List(3) { note(webPerson) }
            assertPillIsWhatATapAdds("threaded=$threaded", threaded)
        }
    }

    // ── Recounting ───────────────────────────────────────────────

    /** The live number after [change], once it settles on [expected]. */
    private fun assertRecounts(expected: Int, change: () -> Unit) = runBlocking(Dispatchers.Default) {
        val scope = CoroutineScope(Dispatchers.Default + Job())
        try {
            val live = livePill().stateIn(scope)
            change()
            val seen = runCatching { withTimeout(2_000) { live.first { it == expected } } }.getOrNull()
            assertTrue("wanted $expected, still ${live.value}", seen == expected)
        } finally {
            scope.cancel()
        }
    }

    @Test fun `reposts off recounts`() {
        feed._feedMode.value = FeedMode.FOLLOWING
        feed._pendingNotes.value = listOf(note(follow), note(follow, "", listOf(listOf("e", "9".repeat(64))), kind = 6))
        assertRecounts(1) { feed.setShowReposts(false) }
    }

    @Test fun `changing the view recounts`() {
        feed._feedMode.value = FeedMode.FOLLOWING
        val root = note(follow)
        feed._notes.value = listOf(replyTo(root))
        feed.doRecomputeFilteredNotes()
        feed._pendingNotes.value = listOf(root, note(follow))
        assertRecounts(2) { }
        assertRecounts(1) { threaded.value = true }
        assertRecounts(2) { threaded.value = false }
    }

    @Test fun `auto-load still lets in a post whose card is showing`() {
        feed._feedMode.value = FeedMode.FOLLOWING
        val root = note(follow)
        feed._notes.value = listOf(replyTo(root))
        feed.doRecomputeFilteredNotes()
        feed._pendingNotes.value = listOf(root)
        assertEquals(PendingPosts(waiting = 1, adds = 0), feed.countPendingPosts(listOf(root), true, FeedThreadMemo()))
    }

    @Test fun `a poll filter recounts with nothing on screen`() {
        feed._feedMode.value = FeedMode.POLLS
        feed._pendingNotes.value = listOf(poll(follow, closed = false))
        assertRecounts(0) { feed._pollStatusFilter.value = PollStatusFilter.CLOSED; feed.doRecomputeFilteredNotes() }
    }

    @Test fun `popular's people filter recounts with the same posts on screen`() {
        feed._feedMode.value = FeedMode.POPULAR
        feed._notes.value = listOf(note(follow, ageSecs = 600))
        feed.doRecomputeFilteredNotes()
        feed._pendingNotes.value = listOf(note(stranger))
        assertRecounts(0) { feed._popularFilter.value = PopularFilter.FOLLOWS; feed.doRecomputeFilteredNotes() }
    }

    private fun pill(threaded: Boolean): Int = feed.countPendingPosts(feed.pendingNotes.value, threaded, FeedThreadMemo()).adds

    private fun livePill() = feed.pendingPosts(threaded, flowOf(emptySet())).map { it.adds }
}
