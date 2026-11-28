package com.nostrvault.service

import com.nostrvault.data.model.FeedMode
import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.WebGate
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Date

/** Underrated on Android, line for line with iOS (Tidy's diff 70c68627, items 1 and 3-7). */
class UnderratedParityTest {
    private fun pk(c: Char) = c.toString().repeat(64)
    private val me = pk('a'); private val follow = pk('b'); private val inWeb = pk('c')
    private val listed = pk('d'); private val stranger = pk('f')

    private fun note(id: String, pubkey: String, at: Long) =
        FeedNote(id = id, pubkey = pubkey, content = "hello", createdAt = Date(at), kind = 1, tags = emptyList())

    private fun underrated(notes: List<FeedNote>, whitelist: Set<String> = emptySet(), scores: Map<String, Double> = emptyMap()) =
        FeedFilterEngine.filterFeedNotes(
            notes = notes, mode = FeedMode.UNDERRATED, blocked = emptySet(), showReposts = true, showReplies = true,
            followedPubkeys = setOf(me, follow), wotPubkeys = setOf(me, follow, inWeb), popularNoteScores = scores,
            // deviceAccountHexes() carries the whitelist too, as the feed passes it.
            ownPubkeys = setOf(me) + whitelist, whitelist = whitelist,
        ).map { it.id }

    // 1. iOS WebGate.judge: whitelist || web || ranked -> inside.
    @Test fun `a whitelisted person is inside the gate`() {
        val notes = listOf(note("listed", listed, 2), note("stranger", stranger, 1))
        assertEquals(emptyList<String>(), underrated(notes))
        assertEquals(listOf("listed"), underrated(notes, whitelist = setOf(listed)))
    }

    @Test fun `the whitelist is judged after the public-key check, as iOS`() {
        val web = WebGate.Web(own = setOf(me), web = emptySet(), whitelist = setOf(listed.uppercase()))
        assertEquals(WebGate.Verdict.INSIDE, WebGate.judge(listed, web, isPublic = { false }))
        assertEquals(WebGate.Verdict.OUTSIDE, WebGate.judge(listed, web, isPublic = { it == listed }))
        // One of your own accounts stays inside first.
        assertEquals(WebGate.Verdict.INSIDE, WebGate.judge(me, web, isPublic = { true }))
    }

    // 3. iOS FeedFilterEngine.swift:168-173.
    @Test fun `equal scores show newest first`() {
        val notes = listOf(note("old", inWeb, 1), note("top", inWeb, 0), note("new", inWeb, 3), note("mid", inWeb, 2))
        val scores = mapOf("old" to 5.0, "new" to 5.0, "mid" to 5.0, "top" to 9.0)
        assertEquals(listOf("top", "new", "mid", "old"), underrated(notes, scores = scores))
    }

    // 4. iOS FeedSpeedPolicy.popularReplacesShown.
    @Test fun `an empty answer never wipes this feed's own list`() {
        assertFalse(LocalDvmFeeds.replacesShown(resultCount = 0, showingOld = true))
        assertTrue(LocalDvmFeeds.replacesShown(resultCount = 0, showingOld = false))
        assertTrue(LocalDvmFeeds.replacesShown(resultCount = 3, showingOld = true))
    }

    // 6. iOS pollForCuratedGraph: Popular and Underrated only, and only with nothing to show.
    @Test fun `ask again while the trust graph is built`() {
        assertTrue(LocalDvmFeeds.reasksForGraph(FeedMode.UNDERRATED, notesShown = false, graphReady = false))
        assertTrue(LocalDvmFeeds.reasksForGraph(FeedMode.POPULAR, notesShown = false, graphReady = false))
        assertFalse(LocalDvmFeeds.reasksForGraph(FeedMode.CATCH_UP, notesShown = false, graphReady = false))
        assertFalse(LocalDvmFeeds.reasksForGraph(FeedMode.UNDERRATED, notesShown = true, graphReady = false))
        assertFalse(LocalDvmFeeds.reasksForGraph(FeedMode.UNDERRATED, notesShown = false, graphReady = true))
        assertEquals(5 * 60 * 1000L, LocalDvmFeeds.GRAPH_POLL_MS * LocalDvmFeeds.GRAPH_POLL_ATTEMPTS)
    }

    // 7. iOS LocalDvmFeed.endOfListStatus / showsEndOfList, iPhone wording.
    @Test fun `the end of a fixed list says so`() {
        assertEquals("That's the underrated list from the last two days. Pull to refresh.", LocalDvmFeeds.endOfListStatus(FeedMode.UNDERRATED))
        assertEquals("That's what's popular from the last day. Pull to refresh.", LocalDvmFeeds.endOfListStatus(FeedMode.POPULAR))
        assertEquals(
            "You're caught up on everyone you follow from the last two weeks. Pull to refresh.",
            LocalDvmFeeds.endOfListStatus(FeedMode.CATCH_UP),
        )
        assertNull(LocalDvmFeeds.endOfListStatus(FeedMode.FOLLOWING))
        assertTrue(LocalDvmFeeds.showsEndOfList(FeedMode.UNDERRATED, hasNotes = true, isLoading = false, hasMore = false))
        assertFalse(LocalDvmFeeds.showsEndOfList(FeedMode.UNDERRATED, hasNotes = true, isLoading = false, hasMore = true))
        assertFalse(LocalDvmFeeds.showsEndOfList(FeedMode.UNDERRATED, hasNotes = true, isLoading = true, hasMore = false))
        assertFalse(LocalDvmFeeds.showsEndOfList(FeedMode.UNDERRATED, hasNotes = false, isLoading = false, hasMore = false))
        assertFalse(LocalDvmFeeds.showsEndOfList(FeedMode.FOLLOWING, hasNotes = true, isLoading = false, hasMore = false))
    }
}
