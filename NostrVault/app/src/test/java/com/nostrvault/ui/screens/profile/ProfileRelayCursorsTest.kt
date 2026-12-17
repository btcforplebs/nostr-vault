package com.nostrvault.ui.screens.profile

import com.nostrvault.data.model.FeedNote
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate
import java.time.ZoneOffset

/**
 * jb55's profile skipped Dec 3 → Nov 5 (nv-parity check, 2026-12-10): a dense
 * relay's first 50 notes reached back to Dec 3, a sparse relay's to Oct 28,
 * and the next page asked both from Oct 28, the oldest of the merged list.
 * These relays page as the real ones do (newest first, `until` inclusive,
 * `limit` 50) and are driven the way ProfileViewModel drives the cursors.
 */
class ProfileRelayCursorsTest {
    private fun day(m: Int, d: Int) = LocalDate.of(2026, m, d).atStartOfDay().toEpochSecond(ZoneOffset.UTC)

    private class Relay(val url: String, val times: List<Long>) {
        /** NIP-01: newest first, created_at <= until, at most limit. */
        fun page(until: Long, limit: Int = ProfileRelayCursors.PAGE_LIMIT) =
            times.filter { it <= until }.sortedDescending().take(limit)
    }

    /** ProfileViewModel's side: dedupe, admit or hold, release, and the list on screen. */
    private class Screen(val relays: List<Relay>) {
        val cursors = ProfileRelayCursors()
        val shown = sortedSetOf<Long>(compareByDescending { it })
        private val seenIds = mutableSetOf<Long>()

        private fun deliver(relay: Relay, events: List<Long>) {
            for (at in events) {
                cursors.seen(relay.url, at)
                if (seenIds.add(at) && cursors.admit(note(at))) shown.add(at)
                cursors.release().forEach { shown.add(it.createdAt.time / 1000) }
            }
            cursors.answered(relay.url)
            // An answer only releases; a shown note is never held again (iOS #3520).
            val before = shown.size
            cursors.release().forEach { shown.add(it.createdAt.time / 1000) }
            assertTrue("the list shrank on an answer", shown.size >= before)
        }

        fun open(silent: Set<Relay> = emptySet()) = relays.forEach {
            // A silent relay dropped on the opening page: as in ProfileViewModel, only onRelayFailed runs, so the
            // cursors never hear of it (no seen, no answered, no missed).
            if (it !in silent) deliver(it, it.page(Long.MAX_VALUE))
        }

        /** One older page, each relay from the cursor [untilFor] gives (null skips it); the fallback is ProfileViewModel's. */
        fun pageOlder(untilFor: (Relay, Long) -> Long?) {
            val fallback = shown.first()
            for (r in relays) untilFor(r, fallback)?.let { deliver(r, r.page(it)) }
        }
    }

    // A dense relay: a note every 3 h for 150 days back from Dec 10, so its
    // first 50 reach Dec 3. A sparse one: every 7th of those, so its first 50
    // reach back to Oct 28.
    private val dense = Relay("wss://dense", (0 until 1200).map { day(12, 10) - it * 3 * 3600L })
    private val sparse = Relay("wss://sparse", dense.times.filterIndexed { i, _ -> i % 7 == 0 })
    private val everything = (dense.times + sparse.times).toSet()

    @Test fun theFixtureIsJb55sShape() {
        assertTrue(dense.page(Long.MAX_VALUE).last() in day(12, 3)..day(12, 4))
        assertTrue(sparse.page(Long.MAX_VALUE).last() in day(10, 28)..day(10, 29))
    }

    @Test fun pagingByEachRelaysOwnCursorLeavesNoGapDec3ToNov5() {
        val screen = Screen(listOf(dense, sparse))
        screen.open()
        while (screen.shown.last() > day(11, 5)) {
            val before = screen.shown.size
            screen.pageOlder { r, fallback -> screen.cursors.untilFor(r.url, fallback) }
            assertTrue("paging stalled", screen.shown.size > before)
            assertNoHole(screen.shown)
        }
        val window = everything.filter { it in day(11, 5)..day(12, 3) }
        assertEquals(window.toSet(), screen.shown.filter { it in day(11, 5)..day(12, 3) }.toSet())
    }

    // On the emulator (2026-12-11) the sparse relay answered first: its notes back to
    // July were admitted before the dense relay had sent anything, so nothing held them.
    // Since iOS #3520 the sparse notes stay on screen (a late answer never pulls shown
    // notes back), so the hole under Dec 3 is there until paging fills it from the dense
    // relay's own cursor; it is filled without a skip.
    @Test fun aSparseRelayAnsweringFirstKeepsItsNotesAndPagingFillsTheGap() {
        val screen = Screen(listOf(sparse, dense))
        screen.open()
        val opened = screen.shown.toSet()
        var pages = 0
        while (dense.times.filter { it >= day(11, 5) }.any { it !in screen.shown } && pages++ < 20) {
            screen.pageOlder { r, fallback -> screen.cursors.untilFor(r.url, fallback) }
        }
        assertTrue(screen.shown.containsAll(opened))
        val window = everything.filter { it in day(11, 5)..day(12, 10) }
        assertEquals(window.toSet(), screen.shown.filter { it in day(11, 5)..day(12, 10) }.toSet())
    }

    // iOS #3497: a relay that sent nothing on the first page is asked from the newest note
    // on screen. From the oldest, it skipped everything it held in between.
    @Test fun aSilentRelayIsAskedFromTheNewestNoteNotTheOldest() {
        val silent = Relay("wss://silent", (0 until 40).map { day(12, 8) - it * 86_400L / 2 })
        val screen = Screen(listOf(dense, sparse, silent))
        screen.open(silent = setOf(silent))
        var pages = 0
        while (screen.shown.last() > silent.times.min() && pages++ < 20) {
            screen.pageOlder { r, fallback -> screen.cursors.untilFor(r.url, fallback) }
        }
        assertTrue(screen.shown.containsAll(silent.times))
    }

    // Tron's #3881 find: a mirror that dropped on the opening page, asked from the newest note, sent a page of notes
    // already shown and stayed unsettled near the top, so it held every older note back and paging ended at 99 of 1000.
    @Test fun aMirrorThatDroppedOnTheOpeningPageNeverStopsPaging() {
        val a = Relay("wss://a", (0 until 1000).map { day(12, 10) - it * 3600L })
        val mirror = Relay("wss://mirror", a.times)
        val screen = Screen(listOf(a, mirror))
        screen.open(silent = setOf(mirror))
        var pages = 0
        while (screen.shown.size < 1000 && pages++ < 40) {
            val before = screen.shown.size
            screen.pageOlder { r, fallback -> screen.cursors.untilFor(r.url, fallback) }
            assertTrue("paging stalled at ${screen.shown.size}", screen.shown.size > before)
        }
        assertEquals(1000, screen.shown.size)
    }

    @Test fun theSparseRelaysOlderNotesWaitUntilTheDenseRelayCatchesUp() {
        val screen = Screen(listOf(dense, sparse))
        screen.open()
        // The sparse relay sent notes back past Oct 28; none show until the dense one gets there.
        assertTrue(screen.shown.last() >= day(12, 3))
        assertNoHole(screen.shown)
    }

    @Test fun eachRelayIsAskedFromTheOldestNoteItSentNotTheOldestOnScreen() {
        val screen = Screen(listOf(dense, sparse))
        screen.open()
        val onScreen = screen.shown.last()
        assertEquals(dense.page(Long.MAX_VALUE).last(), screen.cursors.untilFor(dense.url, onScreen))
        // The sparse relay already sent back to Oct 28: asking it from Dec 3 again would
        // spend the page on notes already held.
        assertEquals(sparse.page(Long.MAX_VALUE).last(), screen.cursors.untilFor(sparse.url, onScreen))
    }

    @Test fun aRelayWithNothingOlderIsNotAskedAgainAndPagingEnds() {
        val tiny = Relay("wss://tiny", listOf(day(12, 9), day(12, 8)))
        val screen = Screen(listOf(tiny))
        screen.open()
        assertEquals(setOf(day(12, 9), day(12, 8)), screen.shown.toSet())
        screen.pageOlder { r, fallback -> screen.cursors.untilFor(r.url, fallback) }
        assertEquals(null, screen.cursors.untilFor(tiny.url, 0))
    }

    @Test fun aRelayThatNeverAnswersAnOlderPageStopsHoldingNotesBack() {
        val c = ProfileRelayCursors()
        for (t in 0 until 50) c.seen("wss://a", day(12, 10) - t * 3600L)
        c.answered("wss://a")
        for (t in 0 until 50) c.seen("wss://b", day(12, 10) - t * 86_400L)
        c.answered("wss://b")
        val old = note(day(11, 1))
        assertEquals(false, c.admit(old))
        c.untilFor("wss://a", 0)
        c.missed("wss://a")
        assertEquals(listOf(old), c.release())
    }

    /** Every note of either relay between the oldest and newest shown is shown. */
    private fun assertNoHole(shown: Set<Long>) {
        val lo = shown.min()
        val missing = everything.filter { it >= lo && it !in shown }
        assertEquals("notes skipped above the oldest shown", emptyList<Long>(), missing)
    }
}

private fun note(at: Long) = FeedNote.fromEvent(
    id = at.toString().padStart(64, '0'), pubkey = "b".repeat(64), content = "x", tags = emptyList(),
    createdAt = at, kind = 1, verify = { true },
)
