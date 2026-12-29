package com.nostrvault.data.model

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * A folded card shows the newest replies, and the open post whatever its age.
 * iOS: `FoldedThreadKeepsOpenPostTests`.
 */
class FoldedThreadKeepsOpenPostTest {
    private fun note(id: String, parent: String, at: Long) =
        FeedNote.fromEvent(id, "alice", "hi", listOf(listOf("e", parent, "", "reply")), at, 1)

    private val replies = (1..5).map { note("r$it", "p", 10L + it) }

    private fun ids(thread: FeedThread, keeping: Set<String> = emptySet()) =
        thread.latestReplies(3, keeping).map { it.id }

    /** "Show" is remembered by root, and a parent that arrives names another one, so the card folds. */
    @Test
    fun keptAfterTheRootChanges() {
        assertEquals("p", FeedThreadGrouping.build(replies).single().rootId)
        val parent = note("p", "g", 5)
        val thread = FeedThreadGrouping.build(replies) { if (it == "p") parent else null }.single()
        assertEquals("g", thread.rootId)
        assertEquals(listOf("p", "r3", "r4", "r5"), ids(thread))
        assertEquals(listOf("p", "r1", "r3", "r4", "r5"), ids(thread, setOf("r1")))
    }

    @Test
    fun keptWhenTwoThreadsJoin() {
        val notes = replies.take(3) + (1..3).map { note("s$it", "q", 20L + it) }
        assertEquals(2, FeedThreadGrouping.build(notes).size)
        val parents = listOf(note("p", "g", 5), note("q", "g", 6)).associateBy { it.id }
        val thread = FeedThreadGrouping.build(notes) { parents[it] }.single()
        assertEquals(listOf("q", "s1", "s2", "s3"), ids(thread))
        assertEquals(listOf("p", "r1", "q", "s1", "s2", "s3"), ids(thread, setOf("r1")))
    }

    @Test
    fun keptWhenAFourthReplyComesIn() {
        val thread = FeedThreadGrouping.build(replies.take(4)).single()
        assertEquals(listOf("r2", "r3", "r4"), ids(thread))
        assertEquals(listOf("r1", "r2", "r3", "r4"), ids(thread, setOf("r1")))
    }

    /** It keeps the reply it answers, so it doesn't read as an answer to the root. */
    @Test
    fun keptWithTheReplyItAnswers() {
        val old = listOf(note("a", "p", 1), note("a1", "a", 2))
        val thread = FeedThreadGrouping.build(old + replies).single()
        assertEquals(listOf("a", "a1", "r3", "r4", "r5"), ids(thread, setOf("a1")))
    }

    /** One the fold shows anyway, or one of another thread, adds nothing. */
    @Test
    fun keepingChangesNothingElse() {
        val thread = FeedThreadGrouping.build(replies).single()
        assertEquals(ids(thread), ids(thread, setOf("r4", "elsewhere")))
    }

    /** Show fewer goes by the newest replies alone, so it still closes a kept post. */
    @Test
    fun showFewerClosesTheKeptPost() {
        assertNull(FeedThreadGrouping.build(replies).single().openAfterFold("r1", 3))
    }
}
