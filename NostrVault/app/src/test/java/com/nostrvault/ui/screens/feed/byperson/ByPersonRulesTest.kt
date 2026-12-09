package com.nostrvault.ui.screens.feed.byperson

import com.nostrvault.data.model.FeedMode
import com.nostrvault.data.model.FeedNote
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ByPersonRulesTest {
    private val alice = "a".repeat(64)
    private val bob = "b".repeat(64)
    private val carol = "c".repeat(64)

    private var n = 0
    private fun note(pubkey: String, at: Long, content: String = "hi", tags: List<List<String>> = emptyList(), kind: Int = 1): FeedNote {
        n += 1
        return FeedNote.fromEvent(n.toString(16).padStart(64, '0'), pubkey, content, tags, at, kind)
    }

    @Test fun onlyFollowsWithNewNotesNewestActivityFirst() {
        val notes = listOf(note(alice, 100), note(alice, 300), note(bob, 200), note(carol, 400))
        val rows = ByPersonRules.rows(notes, setOf(alice, bob), lastSeen = emptyMap())
        assertEquals(listOf(alice, bob), rows.map { it.pubkey })
        assertEquals(2, rows[0].newCount)
        assertEquals(300L, ByPersonRules.createdSec(rows[0].latest))
    }

    @Test fun countsOnlyNotesAfterLastSeenAndDropsCaughtUp() {
        val notes = listOf(note(alice, 100), note(alice, 300), note(bob, 200))
        val rows = ByPersonRules.rows(notes, setOf(alice, bob), lastSeen = mapOf(alice to 100L, bob to 200L))
        assertEquals(listOf(alice), rows.map { it.pubkey })
        assertEquals(1, rows[0].newCount)
    }

    @Test fun repliesAndRepostsDoNotCount() {
        val reply = note(alice, 500, tags = listOf(listOf("e", "f".repeat(64), "", "reply")))
        val repost = note(alice, 600, content = "", kind = 6)
        assertTrue(reply.isReply)
        assertEquals(emptyList<ByPersonRules.Row>(), ByPersonRules.rows(listOf(reply, repost), setOf(alice), emptyMap()))
    }

    @Test fun openingMarksSeenAtNewestNoteNeverEarlier() {
        val notes = listOf(note(alice, 100), note(alice, 300))
        assertEquals(300L, ByPersonRules.seenAfterOpening(alice, notes, previous = null))
        assertEquals(900L, ByPersonRules.seenAfterOpening(alice, notes, previous = 900L))
        assertNull(ByPersonRules.seenAfterOpening(bob, notes, previous = null))
    }

    @Test fun personNotesNewestFirst() {
        val notes = listOf(note(alice, 100), note(bob, 150), note(alice, 300))
        assertEquals(listOf(300L, 100L), ByPersonRules.notesOf(alice, notes).map(ByPersonRules::createdSec))
    }

    @Test fun labels() {
        assertEquals("7", ByPersonRules.countLabel(7))
        assertEquals("99+", ByPersonRules.countLabel(140))
        assertEquals("one two", ByPersonRules.preview("  one\n\n two "))
        assertEquals("Media", ByPersonRules.preview("   "))
    }

    @Test fun sitsRightAfterFollowingInTheMenu() {
        assertEquals(FeedMode.BY_PERSON, FeedMode.entries[FeedMode.FOLLOWING.ordinal + 1])
        assertEquals("By person", FeedMode.BY_PERSON.displayName)
    }
}
