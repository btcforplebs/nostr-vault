package com.nostrvault.ui.components

import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.MessageRef
import org.junit.Assert.assertEquals
import org.junit.Test

/** What the first line of a message card says: what it is, and whose. */
class MessageCardAuthorTest {
    private val alice = "a1".repeat(32)
    private val bob = "b2".repeat(32)
    private val people = mapOf(alice to FeedProfile(alice, name = "alice"), bob to FeedProfile(bob, name = "bob"))
    private val ref = MessageRef("nevent1x", "cd".repeat(32), alice, 1)
    private fun note(by: String) = FeedNote.fromEvent("cd".repeat(32), by, "hi", emptyList(), 10, 1, verify = { false })
    private fun name(note: FeedNote? = null, hidden: String? = null, blocked: Set<String> = emptySet()) =
        MessageCardText.author(ref, note, hidden, blocked, people)

    @Test fun theLinksAuthorUntilThePostIsHere() {
        assertEquals("alice", name())
        assertEquals("bob", name(note(bob)))
    }

    @Test fun aHiddenPostSaysNoMoreThanItsLink() {
        val stream = FeedNote.fromEvent("cd".repeat(32), bob, "", listOf(listOf("d", "x"), listOf("status", "ended")), 10, 30311, verify = { false })
        val bare = ref.copy(kind = null); val live = ref.copy(kind = 30311)
        assertEquals("Live stream · Ended", MessageCardText.label(bare, stream, null))
        assertEquals("Post", MessageCardText.label(bare, stream, MUTED_POST_TEXT))
        assertEquals("Live stream", MessageCardText.label(live, stream, MUTED_POST_TEXT))
        assertEquals("Live stream", MessageCardText.label(live, null, null))
    }

    @Test fun nobodyBlockedOrMutedIsNamedBeforeOrAfter() {
        assertEquals("before the post is here", null, name(blocked = setOf(alice)))
        assertEquals(null, name(note(alice), blocked = setOf(alice)))
        assertEquals("a hidden post", null, name(note(alice), hidden = MUTED_POST_TEXT))
        assertEquals("someone else", "alice", name(blocked = setOf(bob)))
    }
}
