package com.nostrvault.ui.screens.profile

import com.nostrvault.data.model.FeedNote
import com.nostrvault.service.relayloading.EngineCursor
import com.nostrvault.service.relayloading.LoadResult
import io.mockk.unmockkAll
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/** The real view model over relays that answer as NIP-01 says: the list may stop, never jump (Logen 12-23). */
@OptIn(ExperimentalCoroutinesApi::class)
class ProfileDateOrderTest {
    private val main = StandardTestDispatcher()

    @Before fun setMain() = Dispatchers.setMain(main)
    @After fun resetMain() { Dispatchers.resetMain(); unmockkAll() }

    /** Three posts a day for 400 days. */
    private val daily = (0 until 1200).map { post(TOP - it * DAY / 3) }
    /** One every other month, back to 2018: a relay that kept only a few. */
    private val sparse = (1..50).map { post(TOP - it * 60 * DAY - 7, tag = "a") }
    private val everything = (daily + sparse).map { it.at }.toSortedSet(compareByDescending { it })

    private fun TestScope.settle(ms: Long = 12_000) { advanceTimeBy(ms); testScheduler.runCurrent() }

    /** Nothing either relay holds is missing above the last post shown. */
    private fun assertWhole(shown: List<Long>) {
        assertEquals("newest first", shown.sortedDescending(), shown)
        val last = shown.last()
        val missing = everything.filter { it >= last && it !in shown }
        assertTrue("${missing.size} posts missing above the last one shown, ${(TOP - last) / DAY} days back", missing.isEmpty())
    }

    /** The feed had their newest 120 posts already, so the first page brings nothing new. */
    @Test fun aPageThatBringsNothingNewDoesNotLetTheOldPostsOn() = runTest(main) {
        val rig = ProfileScreenRig(listOf(TestRelay("wss://daily", daily), TestRelay("wss://sparse", sparse)), cached = daily.take(120))
        rig.model; settle()
        assertWhole(rig.shown())
        repeat(3) { rig.model.loadOlder(ProfileSection.NOTES); settle(); assertWhole(rig.shown()) }
        assertTrue("paging ended at ${rig.shown().size}", rig.model.hasMoreNotes.value)
    }

    /** Off screen and back: a post opened from the profile, or the app in the background. */
    @Test fun leavingThePageDoesNotLetTheOldPostsOn() = runTest(main) {
        val rig = ProfileScreenRig(listOf(TestRelay("wss://daily", daily), TestRelay("wss://sparse", sparse)))
        rig.model; settle()
        assertWhole(rig.shown())
        rig.model.pauseStream(); settle()
        assertWhole(rig.shown())
        rig.model.resumeStream(); settle()
        assertWhole(rig.shown())
    }

    /** Back after 80 new posts: more than the opening page brings. */
    @Test fun comingBackFillsTheStretchOfNewPosts() = runTest(main) {
        val a = TestRelay("wss://daily", daily.drop(80))
        val rig = ProfileScreenRig(listOf(a, TestRelay("wss://sparse", sparse.filter { it.at < TOP - 40 * DAY })))
        rig.model; settle()
        rig.model.pauseStream(); settle()
        a.posts = daily
        rig.model.resumeStream()
        testScheduler.runCurrent(); assertWhole(rig.shown())
        settle(40_000); assertWhole(rig.shown())
        assertEquals(TOP, rig.shown().first())
        repeat(3) { val n = rig.shown().size; rig.model.loadOlder(ProfileSection.NOTES); settle(); assertWhole(rig.shown()); assertTrue(rig.shown().size > n) }
    }

    @Test fun aRefreshDoesNotLetTheOldPostsOn() = runTest(main) {
        val rig = ProfileScreenRig(listOf(TestRelay("wss://daily", daily), TestRelay("wss://sparse", sparse)))
        rig.model; settle()
        val before = rig.shown()
        rig.model.refresh()
        testScheduler.runCurrent(); assertWhole(rig.shown())
        settle(40_000); assertWhole(rig.shown())
        assertTrue(rig.shown().containsAll(before))
        rig.model.loadOlder(ProfileSection.NOTES); settle(); assertWhole(rig.shown())
        assertTrue(rig.shown().size > before.size)
    }

    /** Media, Replies and Reposts are the same list, so they end where it does. */
    @Test fun everyTabOfTheirPostsStopsAtTheSamePlace() = runTest(main) {
        val rig = ProfileScreenRig(listOf(TestRelay("wss://daily", daily), TestRelay("wss://sparse", sparse)))
        rig.model
        for (tab in listOf(ProfileSection.REPLIES, ProfileSection.MEDIA, ProfileSection.REPOSTS, ProfileSection.NOTES)) {
            rig.model.setSection(tab); settle(); rig.model.loadOlder(); settle(); assertWhole(rig.shown())
        }
    }

    @Test fun theTaggedTabKeepsDateOrderToo() = runTest(main) {
        val me = listOf(listOf("p", PERSON))
        val often = (0 until 400).map { post(TOP - it * DAY / 3, by = ProfileScreenRig.FRIEND, tag = "e", tags = me) }
        val rare = (1..50).map { post(TOP - it * 60 * DAY - 7, by = ProfileScreenRig.FRIEND, tag = "d", tags = me) }
        val rig = ProfileScreenRig(listOf(TestRelay("wss://daily", daily, often), TestRelay("wss://sparse", sparse, rare)))
        rig.model.setSection(ProfileSection.TAGGED); settle()
        fun check() {
            val shown = rig.taggedShown()
            assertEquals(shown.sortedDescending(), shown)
            assertEquals(emptyList<Long>(), (often + rare).map { it.at }.filter { it >= shown.last() && it !in shown })
        }
        check()
        repeat(3) { val n = rig.taggedShown().size; rig.model.loadOlder(ProfileSection.TAGGED); settle(); check(); assertTrue(rig.taggedShown().size > n) }
        rig.model.pauseStream(); settle(); check()
        rig.model.resumeStream(); settle(); check()
    }

    /** Their own posts that name them fill most of a relay's Tagged page: a page with 5 for the tab is still a full one. */
    @Test fun postsThatNameThemselvesDoNotEndTheTaggedList() = runTest(main) {
        val me = listOf(listOf("p", PERSON))
        val own = (0 until 45).map { post(TOP - it * 60, tag = "c", tags = me) }
        val often = (0 until 200).map { post(TOP - 10 - it * DAY / 3, by = ProfileScreenRig.FRIEND, tag = "e", tags = me) }
        val rare = (1..50).map { post(TOP - it * 60 * DAY - 7, by = ProfileScreenRig.FRIEND, tag = "d", tags = me) }
        val rig = ProfileScreenRig(listOf(TestRelay("wss://daily", daily, own + often), TestRelay("wss://sparse", sparse, rare)))
        rig.model.setSection(ProfileSection.TAGGED); settle()
        val shown = rig.taggedShown()
        assertTrue(shown.isNotEmpty())
        assertEquals(emptyList<Long>(), (often + rare).map { it.at }.filter { it >= shown.last() && it !in shown })
    }

    @Test fun nobodyAnswersThenTryAgainCarriesOn() = runTest(main) {
        val (a, b) = TestRelay("wss://daily", daily) to TestRelay("wss://sparse", sparse)
        val rig = ProfileScreenRig(listOf(a, b))
        val seen = mutableListOf<ProfileListEnd>()
        backgroundScope.launch { rig.model.listEnd.collect { seen += it.first } }
        rig.model; settle()
        a.dead = true; b.dead = true
        val before = rig.shown()
        rig.model.loadOlder(); settle()
        assertEquals(ProfileListEnd.NO_ANSWER, rig.model.listEnd.value.first)
        assertTrue(ProfileListEnd.LOADING in seen)
        assertEquals(before, rig.shown())
        a.dead = false; b.dead = false
        rig.model.retryOlder(); settle()
        assertEquals(ProfileListEnd.MORE, rig.model.listEnd.value.first)
        assertWhole(rig.shown()); assertTrue(rig.shown().size > before.size)
    }

    /** An empty profile says so only when someone answered. */
    @Test fun anEmptyTabOffersTryAgainOnlyWhenNobodyAnswered() = runTest(main) {
        val r = TestRelay("wss://daily", emptyList()).apply { dead = true }
        val rig = ProfileScreenRig(listOf(r))
        backgroundScope.launch { rig.model.listEnd.collect { } }
        rig.model; settle(60_000)
        assertEquals(ProfileListEnd.NO_ANSWER, rig.model.listEnd.value.first)
        r.dead = false
        rig.model.retryOlder(ProfileSection.NOTES); settle()
        assertEquals(ProfileListEnd.END, rig.model.listEnd.value.first)
    }

    private fun answer(cursors: List<EngineCursor> = emptyList(), done: Boolean = false, events: List<FeedNote> = emptyList()) = LoadResult(
        stored = 0, done = done, relays = 2, unreached = emptyList(), cursors = cursors,
        events = events.map { n -> buildJsonObject {
            put("id", n.id); put("pubkey", n.pubkey); put("kind", 1); put("created_at", n.at); put("content", "x"); put("tags", buildJsonArray { })
        } },
    )

    /** A stranger's posts come in the engine's answer itself, not through /feed. */
    @Test fun aStrangersPostsComeWithTheEnginesAnswer() = runTest(main) {
        var at = 0
        val rig = ProfileScreenRig(listOf(TestRelay("wss://sparse", sparse))) {
            val page = daily.drop(at).take(50); at += 50
            answer(listOf(EngineCursor("wss://daily", page.last().at, false)), events = page)
        }
        rig.model; settle(); assertWhole(rig.shown())
        assertEquals(50, rig.shown().size)
        repeat(3) { val n = rig.shown().size; rig.model.loadOlder(ProfileSection.NOTES); settle(); assertWhole(rig.shown()); assertTrue(rig.shown().size > n) }
        rig.model.pauseStream(); settle(); assertWhole(rig.shown())
        rig.model.resumeStream(); settle(); rig.model.loadOlder(ProfileSection.NOTES); settle(); assertWhole(rig.shown())
        assertTrue(!rig.model.isLoading.value)
    }

    /** An engine from before it said how far it got lets nothing on: the app pages their own relays, and those decide. */
    @Test fun anOlderEngineNeverLetsTheOldPostsOn() = runTest(main) {
        val theirs = TestRelay("wss://daily", daily).apply { late = true }
        val rig = ProfileScreenRig(listOf(TestRelay("wss://sparse", daily.take(3) + sparse), theirs)) { answer() }
        rig.model; settle(); assertWhole(rig.shown())
        repeat(3) { val n = rig.shown().size; rig.model.loadOlder(ProfileSection.NOTES); settle(); assertWhole(rig.shown()); assertTrue(rig.shown().size > n) }
        rig.model.pauseStream(); rig.model.resumeStream(); settle(); assertWhole(rig.shown())
        assertTrue(!rig.model.isLoading.value)
    }

    /** Their own relay says nothing on the opening page either. */
    @Test fun anOlderEngineAndASilentRelayStop() = runTest(main) {
        val theirs = TestRelay("wss://daily", daily).apply { late = true; dead = true }
        val rig = ProfileScreenRig(listOf(TestRelay("wss://sparse", daily.take(3) + sparse), theirs)) { answer() }
        rig.model; settle()
        assertEquals(daily.take(3).map { it.at }, rig.shown())
        theirs.dead = false
        rig.model.loadOlder(ProfileSection.NOTES); settle(); assertWhole(rig.shown())
        assertTrue(rig.shown().size > 3)
    }

    /** A3 (Tron): a relay only the engine pages has 80 new posts, more than one page, when you come back or refresh. */
    private fun newPostsOnAnEngineRelay(back: (ProfileViewModel) -> Unit) = runTest(main) {
        val theirs = TestRelay("wss://daily", daily.drop(80)).apply { late = true }
        val rig = ProfileScreenRig(listOf(TestRelay("wss://sparse", sparse), theirs)) { until ->
            val page = theirs.page(theirs.posts, until); answer(listOf(EngineCursor("wss://daily", page.last().at, false)), events = page)
        }
        rig.model; settle()
        assertEquals(0, theirs.asked.size)
        theirs.posts = daily
        back(rig.model)
        testScheduler.runCurrent(); assertWhole(rig.shown())
        settle(60_000); assertWhole(rig.shown())
        assertEquals(TOP, rig.shown().first())
        val asked = theirs.asked.size
        rig.model.loadOlder(ProfileSection.NOTES); settle(); assertWhole(rig.shown())
        assertEquals("the engine still pages it for the rest", asked, theirs.asked.size)
    }
    @Test fun comingBackAsksTheEnginesRelaysToo() = newPostsOnAnEngineRelay { it.pauseStream(); it.resumeStream() }
    @Test fun aRefreshAsksTheEnginesRelaysToo() = newPostsOnAnEngineRelay { it.refresh() }

    /** This phone's relay is slow: the page before gives up on it only while this one is being read. */
    @Test fun aPageGivenUpLateDoesNotEndTheNextOne() = runTest(main) {
        val own = TestRelay(ProfileScreenRig.OWN, daily)
        val rig = ProfileScreenRig(listOf(own, TestRelay("wss://sparse", sparse)))
        rig.model; settle(); assertWhole(rig.shown())
        own.holds = true
        rig.model.retryOlder(ProfileSection.NOTES); settle(6_000)
        rig.model.retryOlder(ProfileSection.NOTES); settle(1_000)
        own.dead = true; rig.release(); own.dead = false
        testScheduler.runCurrent(); assertWhole(rig.shown())
        rig.release(); settle(); assertWhole(rig.shown())
        own.holds = false
        repeat(2) { val n = rig.shown().size; rig.model.retryOlder(ProfileSection.NOTES); settle(); assertWhole(rig.shown()); assertTrue(rig.shown().size > n) }
    }

    /** The engine couldn't answer, so the app asked their own relays. Back on the page it does again, though the engine is up. */
    @Test fun comingBackAsksEveryRelayReadBefore() = runTest(main) {
        val theirs = TestRelay("wss://daily", daily.drop(80)).apply { late = true }
        val rig = ProfileScreenRig(listOf(TestRelay("wss://sparse", sparse), theirs)) { null }
        rig.model; settle(20_000); assertTrue(theirs.posts.first().at in rig.shown())
        rig.model.pauseStream(); theirs.posts = daily; rig.model.resumeStream()
        settle(60_000); assertWhole(rig.shown())
        assertEquals(TOP, rig.shown().first())
        val n = rig.shown().size
        rig.model.loadOlder(ProfileSection.NOTES); settle(); assertWhole(rig.shown()); assertTrue(rig.shown().size > n)
    }
}
