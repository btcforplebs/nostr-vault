package com.nostrvault.ui.screens.profile

import com.nostrvault.data.model.FeedNote
import com.nostrvault.service.relayloading.EngineCursor
import com.nostrvault.service.relayloading.LoadResult
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.delay
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** The engine stops, starts late, or stops and starts again while one profile is scrolled: no post is skipped (Tron 12-23, D1). */
@OptIn(ExperimentalCoroutinesApi::class)
class ProfileEngineStopTest {
    /**
     * The app reads [OWN] itself and [count] relays through the engine, whose
     * posts land in /feed. [up]: is it running, by second. A call takes half
     * a second, so it can stop halfway through one; it does in [cutCalls],
     * for a second.
     */
    private inner class Scroll(val test: TestScope, count: Int, val openingFails: Boolean = false, val cutCalls: IntRange = IntRange.EMPTY, val up: (Double) -> Boolean) {
        private val own = (1..200).map { post(TOP - it * 2 * DAY - 3, tag = "9") }
        private val relays = (0 until count).associate { i -> "wss://e$i" to (0 until 230).map { post(TOP - it * DAY - i * 700, tag = "$i") } }
        val all = (relays.values.flatten() + own).map { it.at }.toSet()
        val ofTheApp = own.map { it.at }.toSet()
        private val feed = LinkedHashSet<FeedNote>()
        private val at = HashMap<String, Long>()
        private var top: Long? = null
        private var downUntil = 0.0
        var calls = 0

        private val seconds get() = test.testScheduler.currentTime / 1000.0
        private val clock = { TOP + 60 + test.testScheduler.currentTime / 1000 }
        private val list = ProfileTimeline(clock)
        private val tagged = ProfileTimeline(clock)
        private val engine = object : ProfilePager.Engine {
            override val isRunning get() = seconds >= downUntil && up(seconds)
            override suspend fun load(pubkey: String, until: Long): LoadResult? {
                calls++
                if (calls in cutCalls) downUntil = seconds + 1
                if (openingFails && calls == 1) return null
                if (top.let { it == null || until > it }) { top = until; relays.keys.forEach { at[it] = until } }
                val rows = relays.map { (url, posts) ->
                    val page = posts.filter { it.at <= at[url]!! }.take(50)
                    feed += page
                    page.lastOrNull()?.let { at[url] = it.at }
                    EngineCursor(url, at[url]!!, page.size < 50)
                }
                delay(500)
                return if (isRunning) LoadResult(0, rows.all { it.done }, rows.size, emptyList(), emptyList(), null, rows) else null
            }
            override fun show(res: LoadResult) = Unit
        }
        private val pager = ProfilePager(test.backgroundScope, list, tagged, engine, { list.shown.value.size }, { ProfileSection.NOTES }, {}, clock)
        val shown get() = list.shown.value.map { it.at }.toSet()
        val end get() = pager.endOf(ProfileSection.NOTES)

        private fun send(url: String, posts: List<FeedNote>) = posts.forEach { list.seen(url, it.at); list.add(listOf(it)) }

        fun open() = apply {
            val asks = engine.isRunning
            list.start(); tagged.start()
            if (asks) list.waitsFor(ProfileRelayCursors.ENGINE)
            for (url in listOf(FEED, OWN)) { list.opens(url, url == FEED); tagged.opens(url, url == FEED) }
            pager.open(PERSON, { isTagged, untilFor ->
                if (!isTagged) {
                    untilFor(OWN)?.let { until -> send(OWN, own.filter { it.at <= until }.take(50)); list.answered(OWN) }
                    untilFor(FEED)?.let { until ->
                        if (!engine.isRunning) list.missed(FEED)
                        else { send(FEED, feed.filter { it.at <= until }.sortedByDescending { it.at }.take(50)); list.answered(FEED) }
                    }
                }
                pager.relaySpoke()
            }, asksEngine = asks) { if (it == null) list.forget(ProfileRelayCursors.ENGINE) }
            if (asks) list.openingAnswered(FEED) else list.openingFailed(FEED)
            tagged.openingAnswered(FEED)
            send(OWN, own.take(50)); list.openingAnswered(OWN); tagged.openingAnswered(OWN)
            pager.relaySpoke()
        }

        /** Scrolls as fast as the list lets it; nothing may be missing at any moment past the first page. */
        fun scroll(seconds: Int, among: Set<Long> = all) = repeat(seconds * 4) { n ->
            when (end) {
                ProfileListEnd.MORE -> pager.loadOlder(ProfileSection.NOTES)
                ProfileListEnd.PAUSED, ProfileListEnd.NO_ANSWER -> if (n % 20 == 0) pager.retry(ProfileSection.NOTES)
                else -> Unit
            }
            test.testScheduler.advanceTimeBy(250); test.testScheduler.runCurrent()
            // The newest posts are shown at once, while the first page still comes in.
            val shown = shown
            val last = shown.minOrNull()?.takeIf { this.seconds > 1 } ?: return@repeat
            assertEquals("missing after ${this.seconds} s", 0, among.count { it >= last && it !in shown })
        }
    }

    @Test fun theListHoldsWhenTheEngineStops() {
        for (count in listOf(1, 5)) for (stops in listOf(0.7, 1.4, 1.6, 2.2)) runTest {
            val s = Scroll(this, count) { it < stops }.open()
            s.scroll(90)
            assertNotEquals("$count relays, stopped at $stops s", ProfileListEnd.END, s.end)
            val held = s.shown
            s.scroll(60)
            assertEquals(held, s.shown)
        }
    }

    @Test fun itGoesOnWhenTheEngineIsBack() {
        for (count in listOf(1, 5)) for (stops in listOf(0.7, 1.4, 1.6, 2.2)) for (away in listOf(0.3, 4.0, 40.0)) runTest {
            val s = Scroll(this, count) { it < stops || it >= stops + away }.open()
            s.scroll(100)
            assertEquals("$count relays, stopped at $stops s for $away s", ProfileListEnd.END, s.end)
            assertEquals(s.all, s.shown)
        }
    }

    @Test fun itStopsAndStartsAllTheTime() = runTest {
        val s = Scroll(this, 5) { it % 7 < 4 }.open()
        s.scroll(200)
        assertEquals(ProfileListEnd.END, s.end)
        assertEquals(s.all, s.shown)
    }

    @Test fun itStopsHalfwayThroughOneCallAfterAnother() = runTest {
        val s = Scroll(this, 5, cutCalls = 3..6) { true }.open()
        s.scroll(150)
        assertEquals(ProfileListEnd.END, s.end)
        assertEquals(s.all, s.shown)
    }

    /** The engine is asked only on a page that opened with it: until then the app reads its own relays to their end. */
    @Test fun itStartsLate() {
        for (starts in listOf(0.5, 1.5, 8.0)) runTest {
            val s = Scroll(this, 5) { it >= starts }.open()
            s.scroll(60, among = s.ofTheApp)
            assertEquals(0, s.calls)
            assertEquals("started at $starts s", ProfileListEnd.END, s.end)
            assertTrue(s.shown.containsAll(s.ofTheApp))
        }
    }

    @Test fun itsFirstCallFails() = runTest {
        val s = Scroll(this, 5, openingFails = true) { true }.open()
        s.scroll(60, among = s.ofTheApp)
        assertEquals(ProfileListEnd.END, s.end)
        assertTrue(s.shown.containsAll(s.ofTheApp))
    }

    // ── The rules ──

    private fun ProfileRelayCursors.page(engineSent: Boolean, localsRun: Boolean) {
        ask("app", TOP); seen("app", TOP - DAY); answered("app")
        ask("feed", TOP, again = TOP); missed("feed")
        engineMissed(engineSent)
        settleRound(localsRun)
    }

    private fun book(row: EngineCursor?, floor: Long? = null) = ProfileRelayCursors(pageLimit = 1).apply {
        waitsFor(ProfileRelayCursors.ENGINE)
        opens("app", false); opens("feed", true)
        seen("app", TOP); openingAnswered("app"); seen("feed", TOP); openingAnswered("feed")
        if (row != null || floor != null) applyEngine(listOfNotNull(row), floor, done = false, asked = TOP)
        settleRound()
    }

    @Test fun oneThatIsNotRunningWritesNobodyOff() {
        val rows = listOf<Pair<EngineCursor?, Long?>>(EngineCursor("wss://e", TOP - 9, false) to null, null to TOP - 9)
        for ((row, floor) in rows) {
            val off = book(row, floor); repeat(5) { off.page(engineSent = false, localsRun = false) }
            assertTrue("its relays hold the list", off.engineHasMore)
            assertEquals(ProfileRelayCursors.State.OPEN, off.state("feed"))
            val silent = book(row, floor); repeat(5) { silent.page(engineSent = true, localsRun = true) }
            assertTrue("running and silent, they are set aside", !silent.engineHasMore)
        }
    }

    /** Its relays are at their end, but /feed still holds what they brought. */
    @Test fun feedHoldsTheListAfterItsRelaysAreDone() {
        val c = book(EngineCursor("wss://e", 0, true)); repeat(5) { c.page(engineSent = false, localsRun = false) }
        assertEquals(ProfileRelayCursors.State.OPEN, c.state("feed"))
    }

    /** Only its relays are left: the end of the list says nobody could be asked, and asks again after a while. */
    @Test fun onlyItsRelaysAreLeft() {
        val c = book(EngineCursor("wss://e", TOP - 9, false))
        c.ask("app", TOP); c.answered("app"); c.settleRound()
        c.engineMissed(sent = false)
        assertEquals(ProfileRelayCursors.Outcome.NO_ANSWER, c.settleRound(localsRun = false))
        assertTrue(c.hasSilent)
    }

    @Test fun oneThatNeverSaidWhichRelaysItPagesHoldsNothing() {
        val c = book(row = null); repeat(5) { c.page(engineSent = false, localsRun = false) }
        assertTrue(!c.engineHasMore)
        assertEquals(ProfileRelayCursors.State.ASIDE, c.state("feed"))
    }

    private companion object {
        const val OWN = "wss://own"
        const val FEED = "ws://phone/feed"
    }
}
