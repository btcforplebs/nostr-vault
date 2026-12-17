package com.nostrvault.ui.screens

import com.nostrvault.data.model.FeedNote
import org.junit.Assert.assertEquals
import org.junit.Test
import java.util.Date

/** The thread view's walk up from a focused reply ends on loops and deep chains (crash review A2). */
class FocusedParentChainTest {
    private fun note(id: String, parent: String?) = FeedNote(
        id = id, pubkey = "alice", content = "", createdAt = Date(0), tags = emptyList(), kind = 1,
        repostedBy = null, isReply = parent != null, replyToPubkey = null, parentEventId = parent,
        mediaURLs = emptyList(), linkURLs = emptyList(), quotedEventIds = emptyList(), repostedEventId = null,
    )

    @Test fun walksUpToTheRootRootFirst() {
        val pool = listOf(note("r", null), note("a", "r"), note("b", "a"), note("c", "b"))
        assertEquals(listOf("r", "a", "b"), focusedParentChain("c", pool).map { it.id })
    }

    @Test fun stopsAtAMissingParent() {
        val pool = listOf(note("a", "gone"), note("b", "a"))
        assertEquals(listOf("a"), focusedParentChain("b", pool).map { it.id })
    }

    @Test fun forgedParentPointingBackIntoTheChainEnds() {
        // x's parent is y and y's parent is x: the old loop never ended.
        val pool = listOf(note("x", "y"), note("y", "x"), note("f", "x"))
        assertEquals(listOf("y", "x"), focusedParentChain("f", pool).map { it.id })
    }

    @Test fun parentPointingAtTheFocusedNoteEnds() {
        val pool = listOf(note("p", "f"), note("f", "p"))
        assertEquals(listOf("p"), focusedParentChain("f", pool).map { it.id })
    }

    @Test fun selfParentEnds() {
        val pool = listOf(note("s", "s"), note("f", "s"))
        assertEquals(listOf("s"), focusedParentChain("f", pool).map { it.id })
    }

    @Test fun deepChainIsCapped() {
        val pool = (0..200).map { note("n$it", if (it == 0) null else "n${it - 1}") }
        val chain = focusedParentChain("n200", pool)
        assertEquals(MAX_FOCUSED_PARENTS, chain.size)
        assertEquals("n199", chain.last().id)
        assertEquals("n136", chain.first().id)
    }

    @Test fun unknownFocusHasNoParents() {
        assertEquals(emptyList<FeedNote>(), focusedParentChain("nope", listOf(note("a", null))))
    }
}
