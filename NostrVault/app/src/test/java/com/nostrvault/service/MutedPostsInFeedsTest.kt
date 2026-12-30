package com.nostrvault.service

import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.FeedThreadGrouping
import com.nostrvault.data.model.MuteRules
import com.nostrvault.data.model.MutedThings
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * A post the mute list hides stays out of the places that draw it beside the
 * filtered list: thread roots, parents, fetched replies (RESEARCH muted words
 * check 2026-12-07 §3, Logen "scruples").
 */
class MutedPostsInFeedsTest {

    private val friend = "f".repeat(64)
    private val stranger = "e".repeat(64)
    private val me = "a".repeat(64)
    private val mutes = FeedMuteCheck(MuteRules(MutedThings(words = listOf("scruples"))), setOf(me))

    private fun note(id: String, pubkey: String, content: String, tags: List<List<String>> = emptyList(), kind: Int = 1) =
        FeedNote.fromEvent(id, pubkey, content, tags, 1_700_000_000L, kind, null)

    private val mutedPost = note("1".repeat(64), stranger, "Buy Scruples now!", listOf(listOf("t", "spam")))
    private val outright = FeedMuteCheck(MuteRules(MutedThings(words = listOf("scruples"), hashtags = listOf("spam"))), setOf(me))
    private val known = mapOf(mutedPost.id to mutedPost)

    @Test fun `the check matches the feed filter`() {
        assertTrue(mutes.hides(mutedPost))
        assertFalse(mutes.hides(note("2".repeat(64), stranger, "scruple-free coffee is fine")))
        // Your own posts are never hidden, as in the list.
        assertFalse(mutes.hides(note("3".repeat(64), me, "my scruples")))
        assertTrue(FeedMuteCheck.NONE.isEmpty)
        assertFalse(FeedMuteCheck.NONE.hides(mutedPost))
    }

    @Test fun `a follow's reply to a muted hashtag's post drops the whole conversation`() {
        val reply = note("4".repeat(64), friend, "I agree", listOf(listOf("e", mutedPost.id, "", "root")))
        val other = note("5".repeat(64), friend, "Morning walk by the river")
        // Before: the resolver only checked blocked people and the root came back in full.
        val leaked = FeedThreadGrouping.build(listOf(reply, other)) { known[it] }
        assertEquals(mutedPost, leaked.first { it.rootId == mutedPost.id }.root)

        val threads = FeedThreadGrouping.build(listOf(reply, other)) { id -> outright.asContext(known[id], emptySet()) }
        assertNull(threads.first { it.rootId == mutedPost.id }.root)
        // Like a blocked author's conversation: it goes whole, rather than sit on "Loading the start".
        val kept = FeedThreadGrouping.withoutBlocked(threads, emptySet(), outright::hidesOutright) { known[it] }
        assertEquals(listOf(other.id), kept.map { it.rootId })
    }

    @Test fun `a thread with an unmuted root keeps its replies`() {
        val root = note("6".repeat(64), friend, "What do you all think?")
        val reply = note("7".repeat(64), friend, "Fine", listOf(listOf("e", root.id, "", "root")))
        val threads = FeedThreadGrouping.build(listOf(reply)) { id -> mapOf(root.id to root)[id] }
        val kept = FeedThreadGrouping.withoutBlocked(threads, emptySet(), mutes::hides) { mapOf(root.id to root)[it] }
        assertEquals(listOf(root.id), kept.map { it.rootId })
        assertEquals(2, kept.single().entries.size)
    }

    @Test fun `a muted root nobody fetched yet stays`() {
        val reply = note("8".repeat(64), friend, "Fine", listOf(listOf("e", "9".repeat(64), "", "root")))
        val threads = FeedThreadGrouping.build(listOf(reply))
        // Unknown root: nothing to judge, the card keeps its replies.
        assertEquals(1, FeedThreadGrouping.withoutBlocked(threads, emptySet(), mutes::hides) { null }.size)
    }
}

/** A return to the app asks for the mute list again, at most every few minutes. */
class MuteListRefreshTest {
    @Test fun `never asked is due`() = assertTrue(MuteListRefresh.due(null, 1_000L))

    @Test fun `asked a moment ago is not due`() =
        assertFalse(MuteListRefresh.due(1_000L, 1_000L + MuteListRefresh.MIN_INTERVAL_MS - 1))

    @Test fun `asked long enough ago is due`() =
        assertTrue(MuteListRefresh.due(1_000L, 1_000L + MuteListRefresh.MIN_INTERVAL_MS))
}
