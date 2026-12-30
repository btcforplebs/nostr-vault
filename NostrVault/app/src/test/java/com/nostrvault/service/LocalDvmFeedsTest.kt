package com.nostrvault.service

import com.nostrvault.data.model.FeedMode
import com.nostrvault.data.model.FeedThreadReplies
import com.nostrvault.data.model.isLocalDvm
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import com.nostrvault.data.model.FeedNote
import java.util.Date

/** Popular, Catch Up and Underrated: computed by the relay's local DVM (iOS FeedMode.isLocalDvm). */
class LocalDvmFeedsTest {
    private val a = "a".repeat(64)
    private val b = "b".repeat(64)

    @Test
    fun `exactly the three DVM feeds are local DVM feeds`() {
        assertEquals(
            setOf(FeedMode.POPULAR, FeedMode.CATCH_UP, FeedMode.UNDERRATED),
            FeedMode.entries.filter { it.isLocalDvm }.toSet(),
        )
    }

    @Test
    fun `the new feeds sit after Popular and Groups in the picker`() {
        val order = FeedMode.entries
        val popular = order.indexOf(FeedMode.POPULAR)
        assertEquals(FeedMode.GROUPS, order[popular + 1])
        assertEquals(FeedMode.CATCH_UP, order[popular + 2])
        assertEquals(FeedMode.UNDERRATED, order[popular + 3])
        assertEquals("Catch Up", FeedMode.CATCH_UP.displayName)
        assertEquals("Underrated", FeedMode.UNDERRATED.displayName)
    }

    @Test
    fun `local DVM feeds are cached and threaded but never prewarmed`() {
        for (mode in listOf(FeedMode.CATCH_UP, FeedMode.UNDERRATED)) {
            assertTrue(FeedModeCaches.usesNotePipeline(mode))
            assertTrue(mode in FeedModeCacheDisk.MODES)
            assertTrue(FeedThreadReplies.fetchesReplies(mode))
            assertFalse(shouldPrewarm(mode, notesEmpty = true, restored = false, loadStarted = false))
        }
    }

    @Test
    fun `the follow list goes to the relay as clean lowercase hex`() {
        assertEquals(
            "[\"$a\",\"$b\"]",
            LocalDvmFeeds.followsJson(listOf(a.uppercase(), " $a ", "npub1xyz", "", b)),
        )
        assertEquals("[]", LocalDvmFeeds.followsJson(emptyList()))
    }

    @Test
    fun `empty statuses say why`() {
        assertEquals("Follow people to catch up with them", LocalDvmFeeds.emptyStatus(FeedMode.CATCH_UP, graphReady = false, followsNobody = true))
        assertEquals("Nobody you follow posted lately", LocalDvmFeeds.emptyStatus(FeedMode.CATCH_UP, graphReady = false, followsNobody = false))
        assertEquals("No underrated notes", LocalDvmFeeds.emptyStatus(FeedMode.UNDERRATED, graphReady = true, followsNobody = false))
        assertEquals("Building your web of trust…", LocalDvmFeeds.emptyStatus(FeedMode.UNDERRATED, graphReady = false, followsNobody = false))
        assertEquals("No popular notes", LocalDvmFeeds.emptyStatus(FeedMode.POPULAR, graphReady = true, followsNobody = false))
    }

    /** Logen 2026-11-06: Underrated is only people you don't follow. */
    @Test
    fun `Underrated leaves out people the active account follows`() {
        fun note(id: String, pubkey: String) =
            FeedNote(id = id, pubkey = pubkey, content = "hello", createdAt = Date(1_700_000_000_000L), tags = emptyList(), kind = 1)
        val shown = FeedFilterEngine.filterFeedNotes(
            notes = listOf(note("followed", a), note("out", b)),
            mode = FeedMode.UNDERRATED,
            blocked = emptySet(),
            showReposts = true,
            showReplies = true,
            followedPubkeys = setOf(a),
            wotPubkeys = setOf(a, b),
        )
        assertEquals(listOf("out"), shown.map { it.id })
    }

    // ── Underrated's empty state (haven-go underratedEmptyReason) ──

    @Test
    fun `Underrated reason is read from the relay's empty answer`() {
        assertEquals(UnderratedEmptyReason.WEB_INCOMPLETE, UnderratedEmptyReason.parse("""{"reason":"web_incomplete"}"""))
        assertEquals(UnderratedEmptyReason.NOTHING_QUALIFIED, UnderratedEmptyReason.parse("""{"reason":"nothing_qualified"}"""))
        assertEquals(UnderratedEmptyReason.WEB_NOT_READY, UnderratedEmptyReason.parse("""{"reason":"web_not_ready"}"""))
        // A list of notes, an error, or a reason this build doesn't know: none.
        for (json in listOf("""[{"id":"x"}]""", "[]", """{"error":"relay not running"}""", """{"reason":"something_new"}""", "", null)) {
            assertEquals(json, null, UnderratedEmptyReason.parse(json))
        }
    }

    /** Logen 2026-11-11: a follows-only web offered Refresh, which cannot help. */
    @Test
    fun `Underrated empty state picks the button from the reason`() {
        val incomplete = UnderratedEmptyState.of(UnderratedEmptyReason.WEB_INCOMPLETE, building = false)
        assertEquals("Underrated needs your wider web", incomplete.title)
        assertEquals(UnderratedEmptyState.Action.BUILD_WIDER_NETWORK, incomplete.action)
        for (reason in listOf(UnderratedEmptyReason.NOTHING_QUALIFIED, UnderratedEmptyReason.WEB_NOT_READY, null)) {
            val state = UnderratedEmptyState.of(reason, building = false)
            // iOS's words (LocalDvmFeed.swift UnderratedEmptyState.of) and Refresh Feed.
            assertEquals(
                UnderratedEmptyState(
                    "Nothing underrated yet",
                    "Underrated shows people your follows follow and you don't, once a few people in your web like, repost or zap them. Check back later.",
                    UnderratedEmptyState.Action.REFRESH_FEED,
                ),
                state,
            )
        }
        assertEquals(UnderratedEmptyState.Action.BUILDING_WIDER_NETWORK, UnderratedEmptyState.of(UnderratedEmptyReason.WEB_INCOMPLETE, building = true).action)
        assertEquals(UnderratedEmptyState.Action.BUILDING_WIDER_NETWORK, UnderratedEmptyState.of(null, building = true).action)
    }

    /** Same words as iOS (UnderratedEmptyState in LocalDvmFeed.swift). */
    @Test
    fun `Underrated wider web words match iOS`() {
        assertEquals("Underrated shows people your follows follow, and your vault only knows your follows so far.", UnderratedEmptyState.WIDER_WEB_SUBTITLE)
        assertEquals("Build your wider network", UnderratedEmptyState.BUILD_TITLE)
        assertEquals("Building your wider network\u2026", UnderratedEmptyState.BUILDING_TITLE)
    }

    // Logen 2026-11-15: Underrated refreshes more and shows more (iOS LocalDvmFeedTests).

    @Test
    fun `only Underrated recomputes on every open and on a 10-minute timer`() {
        assertTrue(LocalDvmFeeds.recomputesOnEveryOpen(FeedMode.UNDERRATED))
        assertTrue(LocalDvmFeeds.refreshesWhileOnScreen(FeedMode.UNDERRATED))
        assertFalse(LocalDvmFeeds.recomputesOnEveryOpen(FeedMode.POPULAR))
        assertFalse(LocalDvmFeeds.refreshesWhileOnScreen(FeedMode.CATCH_UP))
        assertEquals(600_000L, LocalDvmFeeds.QUIET_REFRESH_MS)
    }

    @Test
    fun `Underrated shows fifty at a time`() {
        val page = LocalDvmFeeds.pageSize(FeedMode.UNDERRATED)
        assertEquals(50, page)
        assertEquals(null, LocalDvmFeeds.pageSize(FeedMode.POPULAR))
        assertEquals(50, LocalDvmFeeds.shownCount(300, 0, page))
        assertEquals(30, LocalDvmFeeds.shownCount(30, 0, page))
        assertEquals(120, LocalDvmFeeds.shownCount(120, 150, page))
        assertEquals(100, LocalDvmFeeds.shownCount(100, 0, null))
    }

    @Test
    fun `reaching the end asks for fifty more until all are shown`() {
        val page = LocalDvmFeeds.pageSize(FeedMode.UNDERRATED)
        assertEquals(100, LocalDvmFeeds.nextRevealed(300, 50, page))
        assertEquals(100, LocalDvmFeeds.nextRevealed(300, 0, page))
        assertEquals(150, LocalDvmFeeds.nextRevealed(120, 100, page))
        assertEquals(null, LocalDvmFeeds.nextRevealed(120, 150, page))
        assertEquals(null, LocalDvmFeeds.nextRevealed(40, 0, page))
        assertEquals(null, LocalDvmFeeds.nextRevealed(300, 50, null))
    }
}
