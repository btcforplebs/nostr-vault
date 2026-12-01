package com.nostrvault.data.model

import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * A repost of a reply shows the reply icon and "reply to X", the way web
 * does. Display only: [FeedNote.isReply] stays false, so the Replies filter
 * still treats it as a repost and no parent is drawn above it.
 */
class RepostReplyMarkerTest {

    private val reposter = "a".repeat(64)
    private val author = "b".repeat(64)
    private val originalId = "c".repeat(64)
    private val parentAuthor = "d".repeat(64)
    private val parentId = "e".repeat(64)

    private val replyTags = listOf(listOf("e", parentId, "", "reply", parentAuthor), listOf("p", parentAuthor))

    private fun embedded(tags: List<List<String>>, kind: Int = 1) = buildJsonObject {
        put("id", originalId)
        put("kind", kind)
        put("pubkey", author)
        put("created_at", 1_600_000_000L)
        put("tags", JsonArray(tags.map { t -> JsonArray(t.map(::JsonPrimitive)) }))
        put("content", "inner text")
        put("sig", "00")
    }.toString()

    private fun repost(content: String) = FeedNote.fromEvent(
        "f".repeat(64), reposter, content, listOf(listOf("e", originalId), listOf("p", author)),
        1_700_000_000L, 6, verify = { true },
    )

    @Test fun `embedded repost of a reply shows the marker but is not a reply`() {
        val note = repost(embedded(replyTags))
        assertTrue(note.showsReplyMarker)
        assertEquals(parentAuthor, note.shownReplyToPubkey)
        assertFalse("filters still count it as a repost", note.isReply)
        assertNull(note.replyToPubkey)
        assertNull("no parent drawn above a repost", note.parentEventId)
    }

    @Test fun `embedded repost of a plain note shows no marker`() {
        val note = repost(embedded(emptyList()))
        assertFalse(note.showsReplyMarker)
        assertNull(note.shownReplyToPubkey)
    }

    @Test fun `a mention-only e tag is not a reply marker`() {
        assertFalse(repost(embedded(listOf(listOf("e", parentId, "", "mention")))).showsReplyMarker)
    }

    @Test fun `bare repost shows the marker once its original is in`() {
        val bare = repost("")
        assertFalse("its own e and p target is not a reply", bare.showsReplyMarker)
        assertNull(bare.shownReplyToPubkey)

        val original = FeedNote.fromEvent(originalId, author, "inner text", replyTags, 1_600_000_000L, 1)
        val shown = bare.withRepostedOriginal(original)
        assertTrue(shown.showsReplyMarker)
        assertEquals(parentAuthor, shown.shownReplyToPubkey)
        assertFalse(shown.isReply)

        val plain = FeedNote.fromEvent(originalId, author, "x", emptyList(), 1_600_000_000L, 1)
        assertFalse(bare.withRepostedOriginal(plain).showsReplyMarker)
    }

    @Test fun `plain reply is unchanged`() {
        val reply = FeedNote.fromEvent("1".repeat(64), author, "hi", replyTags, 1_600_000_000L, 1)
        assertTrue(reply.isReply)
        assertTrue(reply.showsReplyMarker)
        assertEquals(reply.replyToPubkey, reply.shownReplyToPubkey)
    }
}
