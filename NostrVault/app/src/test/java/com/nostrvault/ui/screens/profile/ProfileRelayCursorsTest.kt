package com.nostrvault.ui.screens.profile

import com.nostrvault.service.relayloading.EngineCursor
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Each relay's place in one list, and the floor under which posts wait. */
class ProfileRelayCursorsTest {
    private val a = "wss://a"
    private val b = "wss://b"
    private val limit = ProfileRelayCursors.PAGE_LIMIT
    private fun page(from: Long, step: Long, n: Int = limit) = (0 until n).map { from - it * step }

    private fun ProfileRelayCursors.opening(key: String, times: List<Long>) { opens(key, false); times.forEach { seen(key, it) }; openingAnswered(key) }
    private fun ProfileRelayCursors.older(key: String, times: List<Long>, finished: Boolean = true): Long? =
        ask(key, TOP)?.also { times.forEach { seen(key, it) }; if (finished) answered(key) else missed(key) }

    @Test fun theFloorIsTheNewestCursorAndEachRelayGoesOnFromItsOwn() {
        val c = ProfileRelayCursors()
        c.opening(a, page(TOP, 3600)); c.opening(b, page(TOP, DAY))
        assertEquals(TOP - 49 * 3600, c.floor)
        assertFalse(c.shows(TOP - 3 * DAY))
        assertEquals(TOP - 49 * 3600, c.ask(a, TOP))
        assertEquals(TOP - 49 * DAY, c.ask(b, TOP))
    }

    @Test fun aRelayThatNeverAnsweredIsAskedFromNow() {
        val c = ProfileRelayCursors()
        c.opening(a, page(TOP, 3600)); c.opens(b, false); c.openingFailed(b)
        assertFalse(c.isSettled)
        assertEquals(TOP + 5, c.ask(b, TOP + 5))
    }

    @Test fun aMissedPageKeepsHoldingUntilTheRelayIsSetAside() {
        val c = ProfileRelayCursors()
        c.opening(a, page(TOP, 3600)); c.opening(b, page(TOP, DAY)); c.settleRound()
        repeat(2) { n ->
            assertEquals("page $n", TOP - 49 * 3600, c.floor)
            c.older(a, emptyList(), finished = false)
            c.older(b, page(c.ask(b, TOP)!!, DAY)); c.settleRound()
        }
        assertEquals(ProfileRelayCursors.State.ASIDE, c.state(a))
    }

    @Test fun whenNobodyAnswersNobodyIsSetAside() {
        val c = ProfileRelayCursors()
        c.opening(a, page(TOP, 3600)); c.opening(b, page(TOP, DAY)); c.settleRound()
        repeat(5) {
            c.older(a, emptyList(), finished = false); c.older(b, emptyList(), finished = false)
            assertTrue(c.nobodyAnswered(c.settleRound()))
        }
        assertEquals(TOP - 49 * 3600, c.floor)
    }

    @Test fun aFullPageOfOneSecondStepsPastItAndIsNotTheEnd() {
        val c = ProfileRelayCursors()
        c.opening(a, page(TOP, 3600))
        val at = c.floor!!
        c.older(a, List(limit) { at })
        assertEquals(ProfileRelayCursors.State.OPEN, c.state(a))
        assertEquals(at - 1, c.floor)
    }

    @Test fun aRelayThatKeepsSendingItsLastPostIsDone() {
        val c = ProfileRelayCursors()
        c.opening(a, page(TOP, 3600))
        c.older(a, listOf(c.floor!!))
        assertEquals(ProfileRelayCursors.State.EXHAUSTED, c.state(a))
        assertNull(c.ask(a, TOP))
        assertFalse(c.hasMore)
    }

    @Test fun onlyARelayNeverHeardFromHoldsTheNewestPostsUp() {
        val c = ProfileRelayCursors()
        c.opens(a, false); c.openingFailed(a, sent = false); c.settleRound()
        assertTrue(c.isHeldUp)
        val heard = ProfileRelayCursors()
        heard.opening(a, page(TOP, 3600)); heard.settleRound()
        heard.ask(a, TOP); heard.unsent(a); heard.settleRound()
        assertFalse("its own place holds the rest", heard.isHeldUp)
    }

    @Test fun aRelayThatIgnoresUntilCountsAsSilent() {
        val c = ProfileRelayCursors()
        c.opening(a, page(TOP, 3600)); c.settleRound()
        c.older(a, page(TOP + 100 * 3600, 60))
        assertTrue(c.nobodyAnswered(c.settleRound()))
        assertEquals(TOP - 49 * 3600, c.floor)
    }

    @Test fun aRelayThatCapsItsPagesHoldsAgainOnceItShowsMore() {
        val c = ProfileRelayCursors()
        c.opening(a, page(TOP, 3600, n = 20))
        assertNull("one short page holds nothing", c.floor)
        assertTrue("but it is asked once more", c.hasMore)
        c.older(a, page(TOP - 20 * 3600, 3600, n = 20))
        assertEquals(TOP - 39 * 3600, c.floor)
    }

    @Test fun whatAnEngineThatCannotSaySentLetsNothingOn() {
        val c = ProfileRelayCursors()
        c.waitsFor(ProfileRelayCursors.ENGINE); c.opening(a, page(TOP, 3600, n = 2))
        c.applyEngine(emptyList(), floor = null, done = false, asked = TOP)
        assertFalse(c.isSettled)
        assertTrue(c.hasMore)
    }

    @Test fun theEnginesRelaysHoldBesideTheAppsOwn() {
        val c = ProfileRelayCursors()
        c.waitsFor(ProfileRelayCursors.ENGINE); c.opening(a, page(TOP, DAY))
        c.applyEngine(listOf(EngineCursor(b, TOP - DAY, false), EngineCursor(a, TOP - 2, false)), floor = TOP - 2, done = false, asked = TOP)
        assertTrue(c.isSettled)
        assertEquals("a's own cursor counts, not the engine's", TOP - DAY, c.floor)
        c.applyEngine(listOf(EngineCursor(b, 0, true)), floor = null, done = true, asked = TOP)
        assertEquals(TOP - 49 * DAY, c.floor)
    }

    @Test fun anEngineRelayThatNeverMovesIsSetAside() {
        val c = ProfileRelayCursors()
        c.waitsFor(ProfileRelayCursors.ENGINE)
        val rows = { at: Long -> listOf(EngineCursor(a, at, false), EngineCursor(b, TOP, false)) }
        c.applyEngine(rows(TOP - DAY), null, false, TOP); c.settleRound()
        assertFalse(c.isSettled)
        c.applyEngine(rows(TOP - 2 * DAY), null, false, TOP); c.settleRound()
        assertTrue(c.isSettled)
        assertEquals(TOP - 2 * DAY, c.floor)
    }

    @Test fun postsThatNameThemselvesMayFillATaggedPage() {
        val c = ProfileRelayCursors()
        c.opens(a, false); page(TOP, DAY, n = 10).forEach { c.seen(a, it) }
        c.openingAnswered(a, others = 40)
        assertEquals(TOP - 9 * DAY, c.floor)
    }

    @Test fun thisPhonesOwnRelayIsNeverSetAsideWhileTheEngineRuns() {
        for (runs in listOf(true, false)) {
            val c = ProfileRelayCursors()
            c.opens("ws://own", true); c.openingFailed("ws://own"); c.opening(a, page(TOP, 3600)); c.settleRound(runs)
            repeat(3) {
                c.ask("ws://own", TOP); c.missed("ws://own")
                c.older(a, page(c.ask(a, TOP)!!, 3600)); c.settleRound(runs)
            }
            assertEquals(!runs, c.isSettled)
            // And it is read again on every page, set aside or not.
            assertEquals(TOP, c.ask("ws://own", TOP)); c.answered("ws://own")
            assertTrue(c.isSettled)
        }
    }
}
