package com.nostrvault.ui.screens

import com.nostrvault.data.model.FeedNote
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Note detail keeps who reposted a repost it opened as the original. */
class OpenedRepostTest {
    private val author = "a".repeat(64)
    private val reposter = "b".repeat(64)
    private val originalId = "1".repeat(64)
    private val repostId = "2".repeat(64)

    private val original = FeedNote.fromEvent(
        id = originalId, pubkey = author, content = "hello", tags = emptyList(),
        createdAt = 1_700_000_000, kind = 1,
    )
    private val bareRepost = FeedNote.fromEvent(
        id = repostId, pubkey = reposter, content = "", tags = listOf(listOf("e", originalId), listOf("p", author)),
        createdAt = 1_700_000_100, kind = 6, verify = { false },
    )

    @Test
    fun bareRepostOpenedAsOriginalCreditsTheReposter() {
        val opened = OpenedRepost.of(bareRepost, original)
        assertEquals(OpenedRepost(originalId, reposter), opened)
        assertEquals(reposter, opened!!.reposterFor(original))
    }

    @Test
    fun feedDrawnRepostCreditsTheReposterNotTheAuthor() {
        val drawn = bareRepost.withRepostedOriginal(original)
        assertEquals(author, drawn.pubkey)
        assertEquals(reposter, OpenedRepost.of(drawn, original)!!.reposter)
    }

    @Test
    fun lineGoesOnceAnotherNoteIsFocused() {
        val opened = OpenedRepost.of(bareRepost, original)!!
        val reply = FeedNote.fromEvent(
            id = "3".repeat(64), pubkey = author, content = "reply", tags = listOf(listOf("e", originalId, "", "reply")),
            createdAt = 1_700_000_200, kind = 1,
        )
        assertNull(opened.reposterFor(reply))
        assertNull(opened.reposterFor(null))
    }

    @Test
    fun repostShownItselfHasNoLine() {
        assertNull(OpenedRepost.of(bareRepost, bareRepost))
    }
}
