package com.nostrvault.ui.screens.profile

import com.nostrvault.data.model.FeedNote
import com.nostrvault.service.relayloading.EngineCursor
import com.nostrvault.service.relayloading.LoadResult
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Pages over relays that hang, cap, resend or stop heeding `until`: what is on the page never has a gap above it. */
@OptIn(ExperimentalCoroutinesApi::class)
class ProfilePagerTest {
    /** How a relay answers a page: its posts and whether an EOSE follows; null never answers. */
    private class R(val url: String, val posts: List<FeedNote>, var reply: (R, Long) -> Pair<List<FeedNote>, Boolean>? = { r, until -> r.page(until) to true }) {
        val asked = mutableListOf<Long>()
        /** Its next pages fail: true refused or dropped, false never sent. */
        var fails: Boolean? = null
        fun page(until: Long, limit: Int = 50) = posts.filter { it.at <= until }.sortedByDescending { it.at }.take(limit)
    }

    private class FakeEngine(val answer: suspend (Int, Long) -> LoadResult?) : ProfilePager.Engine {
        val asked = mutableListOf<Long>()
        override val isRunning = true
        override suspend fun load(pubkey: String, until: Long): LoadResult? { asked += until; return answer(asked.size, until) }
        var show: (LoadResult) -> Unit = {}
        override fun show(res: LoadResult) = show.invoke(res)
    }

    private inner class Page(val test: TestScope, val relays: List<R>, val engine: ProfilePager.Engine? = null, val local: String? = null) {
        val scope: CoroutineScope = test.backgroundScope
        private val clock = { TOP + 60 + test.testScheduler.currentTime / 1000 }
        val list = ProfileTimeline(clock)
        val tagged = ProfileTimeline(clock)
        var settled = 0
        val pager: ProfilePager = ProfilePager(scope, list, tagged, engine ?: FakeEngine { _, _ -> null },
            { list.shown.value.size }, { ProfileSection.NOTES }, { settled++ }, clock)
        val shown get() = list.shown.value.map { it.at }
        val end get() = pager.endOf(ProfileSection.NOTES)

        fun open(silent: Set<R> = emptySet(), unsent: Boolean = false) {
            val first = list.start(); tagged.start()
            if (engine?.isRunning == true && first) list.waitsFor(ProfileRelayCursors.ENGINE)
            relays.forEach { list.opens(it.url, it.url == local); tagged.opens(it.url, it.url == local) }
            (engine as? FakeEngine)?.show = { res -> add(engineBrings.removeFirstOrNull().orEmpty()) }
            pager.open(PERSON, { isTagged, untilFor -> if (!isTagged) ask(untilFor) else relays.forEach { untilFor(it.url)?.let { _ -> tagged.answered(it.url); pager.relaySpoke() } } },
                asksEngine = engine?.isRunning == true && first) { }
            for (r in relays) {
                if (r !in silent) { r.page(Long.MAX_VALUE).forEach { list.seen(r.url, it.at); list.add(listOf(it)) }; list.openingAnswered(r.url); tagged.openingAnswered(r.url) }
                else { list.openingFailed(r.url, !unsent); tagged.openingFailed(r.url, !unsent) }
                pager.relaySpoke()
            }
            settle()
        }
        val engineBrings = ArrayDeque<List<FeedNote>>()
        fun add(notes: List<FeedNote>) = notes.forEach { list.add(listOf(it)) }

        private fun ask(untilFor: (String) -> Long?) = relays.forEach { r ->
            val until = untilFor(r.url) ?: return@forEach
            r.asked += until
            scope.launch {
                delay(50)
                r.fails?.let { sent -> list.missed(r.url, sent); pager.relaySpoke(); return@launch }
                val (posts, eose) = r.reply(r, until) ?: return@launch
                posts.forEach { list.seen(r.url, it.at); list.add(listOf(it)) }
                if (eose) list.answered(r.url)
                pager.relaySpoke()
            }
        }

        fun settle(ms: Long = 40_000) { test.testScheduler.advanceTimeBy(ms); test.testScheduler.runCurrent() }
        fun older() { pager.loadOlder(ProfileSection.NOTES); settle(); assertWhole() }

        /** Nothing any relay holds is missing above the last post shown. */
        fun assertWhole(among: List<FeedNote> = relays.flatMap { it.posts }) {
            assertEquals("newest first", shown.sortedDescending(), shown)
            val last = shown.lastOrNull() ?: return
            val missing = among.map { it.at }.distinct().filter { it >= last && it !in shown }
            assertTrue("${missing.size} missing, ${(TOP - last) / DAY} days back", missing.isEmpty())
        }
    }

    private fun every(step: Long, n: Int, tag: String = "", from: Long = TOP) = (0 until n).map { post(from - it * step, tag = tag) }
    private val dense = every(DAY / 8, 1200)
    private val sparse = every(9 * DAY, 100, "5")

    @Test fun pagesAreWholeToTheVeryEnd() = runTest {
        val p = Page(this, listOf(R("wss://a", dense), R("wss://b", sparse))); p.open(); p.assertWhole()
        var n = 0
        while (p.end == ProfileListEnd.MORE && n++ < 60) p.older()
        assertEquals(ProfileListEnd.END, p.end)
        assertEquals((dense + sparse).map { it.at }.toSet(), p.shown.toSet())
    }

    @Test fun aRelayThatDroppedOnTheOpeningPageLosesNothing() = runTest {
        val late = R("wss://late", every(DAY / 2, 40, "7", TOP - 9))
        val p = Page(this, listOf(R("wss://a", dense), R("wss://b", sparse), late)); p.open(silent = setOf(late))
        repeat(6) { p.older() }
        assertTrue(p.shown.containsAll(late.posts.map { it.at }))
    }

    /** M3: it answered once, then hangs. The others carry on; what was shown stays. */
    @Test fun aRelayThatHangsIsSetAsideAfterTwoPages() = runTest {
        val a = R("wss://a", dense); val b = R("wss://b", sparse)
        val p = Page(this, listOf(a, b)); p.open()
        a.reply = { _, _ -> null }
        val stuck = p.shown
        p.pager.loadOlder(ProfileSection.NOTES); p.settle()
        assertEquals("one silent page lets nothing on", stuck, p.shown)
        p.pager.loadOlder(ProfileSection.NOTES); p.settle()
        assertTrue(p.shown.size > stuck.size)
    }

    @Test fun nobodyAnswersThenTryAgain() = runTest {
        val a = R("wss://a", dense); val b = R("wss://b", sparse)
        val p = Page(this, listOf(a, b)); p.open()
        val full = a.reply
        a.reply = { _, _ -> null }; b.reply = { _, _ -> null }
        val before = p.shown
        repeat(4) { p.pager.retry(ProfileSection.NOTES); p.settle(); assertEquals(ProfileListEnd.NO_ANSWER, p.end); assertEquals(before, p.shown) }
        a.reply = full; b.reply = full
        p.pager.retry(ProfileSection.NOTES)
        testScheduler.runCurrent(); assertEquals(ProfileListEnd.LOADING, p.end)
        p.settle(); p.assertWhole()
        assertEquals(ProfileListEnd.MORE, p.end)
        assertTrue(p.shown.size > before.size)
    }

    /** M3: it sends its last post for ever. */
    @Test fun aRelayThatResendsItsLastPostEnds() = runTest {
        val a = R("wss://a", dense.take(60))
        a.reply = { r, until -> r.page(until).ifEmpty { listOf(r.posts.last()) } to true }
        val p = Page(this, listOf(a)); p.open()
        var n = 0
        while (p.end == ProfileListEnd.MORE && n++ < 20) p.older()
        assertEquals(ProfileListEnd.END, p.end)
        assertTrue("asked ${a.asked.size} times", a.asked.size <= 4)
        assertEquals(60, p.shown.size)
    }

    @Test fun aRelayThatIgnoresUntilSaysNoAnswer() = runTest {
        val a = R("wss://a", dense, { r, _ -> r.page(Long.MAX_VALUE) to true })
        val p = Page(this, listOf(a)); p.open(); p.older()
        assertEquals(ProfileListEnd.NO_ANSWER, p.end)
        assertEquals(50, p.shown.size)
    }

    /** 120 posts of one second can't all be asked for, but those under them still come. */
    @Test fun aSecondWithMoreThanAPageDoesNotEndTheList() = runTest {
        val burst = (0 until 120).map { FeedNote.fromEvent("%064x".format(it + 1), PERSON, "x", emptyList(), TOP - DAY, 1, verify = { true }) }
        val under = every(DAY, 30, "3", TOP - 2 * DAY)
        val p = Page(this, listOf(R("wss://a", burst + under))); p.open()
        repeat(4) { p.older() }
        assertTrue(p.shown.containsAll(under.map { it.at }))
        assertEquals(ProfileListEnd.END, p.end)
    }

    /** M1: a few cached or relay posts don't count as everything while the engine is still looking. */
    @Test fun theOpeningWaitsForTheEngine() = runTest {
        val old = every(400 * DAY, 4, "4", TOP - 500 * DAY)
        val new = every(DAY, 50, "2")
        val engine = FakeEngine { _, _ -> delay(7_000); LoadResult(50, false, 1, emptyList(), emptyList(), TOP - 49 * DAY, listOf(EngineCursor("wss://e", TOP - 49 * DAY, false))) }
        val p = Page(this, listOf(R("wss://a", listOf(new.first()) + old)), engine)
        p.engineBrings += new
        p.open()
        p.assertWhole(new + old)
        assertEquals(new.map { it.at }, p.shown)
    }

    /** An engine from before floor and cursors: it can't say where it is, so it never lets held posts on. */
    @Test fun anEngineThatCannotSayNeverLetsHeldPostsOn() = runTest {
        val feed = every(DAY / 24, 10) + every(300 * DAY, 5, "4", TOP - 300 * DAY)
        val engine = FakeEngine { _, _ -> LoadResult(20, false, 3, emptyList(), emptyList()) }
        val p = Page(this, listOf(R("ws://own/feed", feed)), engine, local = "ws://own/feed"); p.open()
        repeat(5) { p.pager.retry(ProfileSection.NOTES); p.settle(); assertTrue("reached ${(TOP - p.shown.last()) / DAY} days back", p.shown.last() > TOP - 2 * DAY) }
        assertEquals(ProfileListEnd.NO_ANSWER, p.end)
    }

    @Test fun aLostEngineAnswerStartsItsScrollOver() = runTest {
        val engine = FakeEngine { n, until ->
            if (n == 2) null else LoadResult(1, false, 1, emptyList(), emptyList(), null, listOf(EngineCursor("wss://e", until - n * DAY, false)))
        }
        val p = Page(this, listOf(R("wss://a", dense)), engine); p.open()
        repeat(3) { p.pager.retry(ProfileSection.NOTES); p.settle() }
        val (one, two, three, four) = engine.asked
        assertEquals(one, two)
        assertTrue("$three after $two", three > two)
        assertEquals(three, four)
    }

    /** Back on the page after more than one page of new posts. */
    @Test fun theStretchAboveWhatWasHereIsFilled() = runTest {
        val before = R("wss://a", dense.drop(300))
        val p = Page(this, listOf(before)); p.open()
        val was = p.shown
        p.pager.close(); p.settle()
        assertEquals(was, p.shown)
        assertFalse(p.shown.isEmpty())
        // The same lists, a new stream.
        val r = R("wss://a", dense)
        p.list.start(); p.tagged.start(); p.list.opens(r.url, false); p.tagged.opens(r.url, false)
        val stream = ProfilePager.Stream { isTagged, untilFor -> if (!isTagged) untilFor(r.url)?.let { until ->
            r.page(until).forEach { p.list.seen(r.url, it.at); p.list.add(listOf(it)) }; p.list.answered(r.url); p.pager.relaySpoke() } }
        p.pager.open(PERSON, stream, asksEngine = false) { }
        r.page(Long.MAX_VALUE).forEach { p.list.seen(r.url, it.at); p.list.add(listOf(it)) }
        p.list.openingAnswered(r.url); p.tagged.openingAnswered(r.url); p.pager.relaySpoke()
        testScheduler.runCurrent(); p.assertWhole(dense)
        p.settle(); p.assertWhole(dense)
        assertTrue(p.shown.containsAll(was) && p.shown.first() == TOP)
    }

    // ── Tron's review of 5b3f404bd ──

    /** A1: one relay drops for a moment while the end of the list asks page after page. */
    @Test fun aMomentsDropWritesNobodyOff() = runTest {
        val a = R("wss://a", dense); val b = R("wss://b", sparse)
        val p = Page(this, listOf(a, b)); p.open()
        a.fails = true
        repeat(3) { p.pager.loadOlder(ProfileSection.NOTES); p.settle(300); p.assertWhole() }
        a.fails = null
        p.settle(); p.assertWhole()
        repeat(3) { val n = p.shown.size; p.older(); assertTrue(p.shown.size > n) }
    }

    /** A page that never went out says nothing about the relay, however often. */
    @Test fun aPageNeverSentIsNoMissAndNoAnswer() = runTest {
        val a = R("wss://a", dense); val b = R("wss://b", every(DAY / 2, 1200, "5"))
        val p = Page(this, listOf(a, b)); p.open()
        val before = p.shown
        a.fails = false
        repeat(6) { p.pager.retry(ProfileSection.NOTES); p.settle(); assertEquals(before, p.shown) }
        a.fails = null
        p.pager.retry(ProfileSection.NOTES); p.settle(); p.assertWhole()
        assertTrue(p.shown.size > before.size)
    }

    /** No room for a relay from the start, however far the others get. */
    @Test fun nothingGoesOnUnderARelayNeverAsked() = runTest {
        val a = R("wss://a", dense); val b = R("wss://b", every(DAY / 2, 1200, "5"))
        val p = Page(this, listOf(a, b)); b.fails = false; p.open(silent = setOf(b), unsent = true)
        val first = p.shown
        assertEquals("the newest show meanwhile", 50, first.size)
        repeat(6) { p.pager.retry(ProfileSection.NOTES); p.settle(); assertEquals(first, p.shown) }
        b.fails = null
        p.pager.retry(ProfileSection.NOTES); p.settle(); p.assertWhole()
        assertTrue(p.shown.size > first.size)
    }

    @Test fun whenNothingCouldBeSentTheListOffersTryAgain() = runTest {
        // It has posts left itself, so only the page that couldn't go out says so.
        val feed = R("ws://own/feed", every(DAY, 1500, "8")); val a = R("wss://a", dense)
        val p = Page(this, listOf(a, feed), local = "ws://own/feed"); p.open()
        a.fails = false
        p.pager.loadOlder(ProfileSection.NOTES); p.settle()
        assertEquals(ProfileListEnd.NO_ANSWER, p.end)
        a.fails = null
        p.pager.retry(ProfileSection.NOTES); p.settle(); p.assertWhole()
        assertEquals(ProfileListEnd.MORE, p.end)
    }

    /** What the engine brings goes into /feed, whose reads numbered [failFeedOn] get no answer. */
    private fun feedRun(test: TestScope, failFeedOn: IntRange, inFeed: List<FeedNote>, each: Int = 50): Page {
        val stored = inFeed.toMutableList(); var reads = 0
        val feed = R("ws://own/feed", stored)
        feed.reply = { r, until -> reads++; if (reads in failFeedOn) null else r.page(until) to true }
        val engine = FakeEngine { n, _ ->
            val page = dense.drop(each * (n - 1)).take(each); stored += page
            LoadResult(50, false, 1, emptyList(), emptyList(), null, listOf(EngineCursor("wss://e", page.last().at, false)))
        }
        return Page(test, listOf(R("wss://b", sparse), feed), engine, local = "ws://own/feed")
    }

    /** A2: /feed can't be read for many pages: the engine's word waits, and nothing is passed over once it can. */
    @Test fun theEnginesWordWaitsUntilFeedWasRead() = runTest {
        for (each in listOf(50, 30)) { // a full page of /feed, and less than one
            val p = feedRun(this, 2..6, emptyList(), each); p.open()
            repeat(12) { p.pager.retry(ProfileSection.NOTES); p.settle(); p.assertWhole(dense + sparse) }
            assertTrue("reached ${p.shown.size}", p.shown.size > 200)
        }
    }

    /** /feed had a page of far older posts already: the engine's new ones above them are read all the same. */
    @Test fun feedIsReadAgainFromAboveWhatItHeld() = runTest {
        val old = every(20 * DAY, 80, "6", TOP - 40 * DAY)
        val p = feedRun(this, IntRange.EMPTY, old); p.open(); p.assertWhole(dense + sparse + old)
        repeat(10) { p.pager.retry(ProfileSection.NOTES); p.settle(); p.assertWhole(dense + sparse + old) }
        assertTrue(p.shown.size > 200)
    }

    /** With the relay off nothing is stored there, and its silence can't hold everyone's list for good. */
    @Test fun thisPhonesRelaySwitchedOffDoesNotStopTheList() = runTest {
        val off = object : ProfilePager.Engine {
            override val isRunning = false
            override suspend fun load(pubkey: String, until: Long): LoadResult? = null
            override fun show(res: LoadResult) = Unit
        }
        val own = R("ws://own", emptyList()).apply { fails = true }
        // Days apart, so nothing of it shows early.
        val p = Page(this, listOf(R("wss://a", every(5 * DAY, 300)), R("wss://b", sparse), own), off, local = "ws://own")
        p.open(silent = setOf(own))
        repeat(4) { p.pager.retry(ProfileSection.NOTES); p.settle(); p.assertWhole() }
        assertTrue(p.shown.size > 100)
    }

    /** Low (a): the last page ran out of time, and its answer comes while the next is on its way. */
    @Test fun aLateAnswerIsNotTheNextPages() {
        val l = ProfileTimeline { TOP + 60 }; l.start()
        l.opens("ws://own/feed", true); l.openingAnswered("ws://own/feed"); l.openingOver()
        repeat(2) { l.beginPage(false); l.askLocal("ws://own/feed", true); l.endRounds(); assertFalse(l.localWasRead); l.endPage() }
        l.beginPage(false); l.askLocal("ws://own/feed", true)
        l.answered("ws://own/feed"); l.missed("ws://own/feed")
        assertTrue(l.isAsking("ws://own/feed")); assertFalse(l.localWasRead)
        l.answered("ws://own/feed")
        assertFalse(l.isAsking("ws://own/feed")); assertTrue(l.localWasRead)
    }
}
