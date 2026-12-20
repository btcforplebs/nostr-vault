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

    @Test fun countsOnlyNotesAfterLastSeenAndKeepsCaughtUp() {
        val notes = listOf(note(alice, 100), note(alice, 300), note(bob, 200))
        val rows = ByPersonRules.rows(notes, setOf(alice, bob), lastSeen = mapOf(alice to 100L, bob to 200L))
        // Bob is read: he stays in the list, just with nothing new (user feedback f278dac8).
        assertEquals(listOf(alice, bob), rows.map { it.pubkey })
        assertEquals(listOf(1, 0), rows.map { it.newCount })
    }

    @Test fun openingSomeoneKeepsTheirRowAsRead() {
        val notes = listOf(note(alice, 100), note(alice, 300))
        val seen = mapOf(alice to ByPersonRules.seenAfterOpening(alice, notes, previous = null)!!)
        val rows = ByPersonRules.rows(notes, setOf(alice), seen)
        assertEquals(listOf(alice), rows.map { it.pubkey })
        assertEquals(0, rows[0].newCount)
        assertEquals(300L, ByPersonRules.createdSec(rows[0].latest))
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

    @Test fun threadedViewTakesTheirRepliesButNeverReposts() {
        val root = note(bob, 50, content = "bob's post")
        val reply = note(alice, 200, tags = listOf(listOf("e", root.id, "", "reply")))
        val post = note(alice, 100)
        val repost = note(alice, 300, content = "", kind = 6)
        val notes = listOf(root, reply, post, repost)
        // Expanded: top-level only, as before.
        assertEquals(listOf(post.id), ByPersonRules.notesOf(alice, notes).map { it.id })
        // Threaded: the reply too, newest first; the repost and bob's post stay out.
        assertEquals(listOf(reply.id, post.id), ByPersonRules.notesOf(alice, notes, withReplies = true).map { it.id })
        assertTrue(ByPersonRules.kept(reply))
        assertEquals(false, ByPersonRules.kept(repost))
        // A reply never counts as new, and opening still marks seen at the newest top-level note.
        assertEquals(1, ByPersonRules.rows(notes, setOf(alice), emptyMap()).single().newCount)
        assertEquals(100L, ByPersonRules.seenAfterOpening(alice, notes, previous = null))
    }

    @Test fun threadedPersonNotesGroupUnderTheConversationStart() {
        // Following's grouping (FeedThreadGrouping) over the person's notes: their
        // reply sits under bob's post, resolved from the feed, as in Following.
        val root = note(bob, 50, content = "bob's post")
        val reply = note(alice, 200, tags = listOf(listOf("e", root.id, "", "root")))
        val post = note(alice, 100)
        val mine = ByPersonRules.notesOf(alice, listOf(reply, post), withReplies = true)
        val threads = com.nostrvault.data.model.FeedThreadGrouping.build(mine) { id -> root.takeIf { it.id == id } }
        assertEquals(listOf(root.id, post.id), threads.map { it.rootId })
        assertEquals(listOf(root.id, reply.id), threads[0].entries.map { it.note.id })
        assertEquals(1, threads[0].entries[1].depth)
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

    // Issue #3977: with the Reposts toggle on, a repost sits under the person who reposted it.
    private fun embeddedRepost(reposter: String, author: String, at: Long, text: String): FeedNote {
        n += 1
        val inner = """{"id":"${"e".repeat(64)}","pubkey":"$author","kind":1,"created_at":10,"tags":[],"content":"$text","sig":"s"}"""
        return FeedNote.fromEvent(n.toString(16).padStart(64, '0'), reposter, inner, listOf(listOf("e", "e".repeat(64))), at, 6,
            verify = { true })
    }

    @Test fun repostsSitUnderTheReposterWhenOn() {
        val rp = embeddedRepost(alice, carol, 600, "carol  words")
        val bare = note(bob, 500, content = "", tags = listOf(listOf("e", "9".repeat(64))), kind = 6)
        val post = note(alice, 100)
        assertEquals(carol, rp.pubkey)
        assertEquals(alice, ByPersonRules.owner(rp))
        val notes = listOf(rp, bare, post)
        // Off: as before, only Alice's own note.
        assertEquals(listOf(alice), ByPersonRules.rows(notes, setOf(alice, bob), emptyMap()).map { it.pubkey })
        // On: Alice's row leads with her repost; Bob's bare repost gives him a row; Carol (not followed) gets none.
        val rows = ByPersonRules.rows(notes, setOf(alice, bob), mapOf(alice to 200L), reposts = true)
        assertEquals(listOf(alice, bob), rows.map { it.pubkey })
        assertEquals(rp.id, rows[0].latest.id)
        assertEquals(1, rows[0].newCount)
        assertEquals(listOf(rp.id, post.id), ByPersonRules.notesOf(alice, notes, reposts = true).map { it.id })
        assertEquals(listOf(rp.id, post.id), ByPersonRules.notesOf(alice, notes, withReplies = true, reposts = true).map { it.id })
        assertEquals(emptyList<FeedNote>(), ByPersonRules.notesOf(carol, notes, reposts = true))
        assertEquals(600L, ByPersonRules.seenAfterOpening(alice, notes, null, reposts = true))
        assertEquals(100L, ByPersonRules.seenAfterOpening(alice, notes, null))
    }

    @Test fun repostPreviewSaysItIsARepost() {
        assertEquals("Reposted: carol words", ByPersonRules.preview(embeddedRepost(alice, carol, 1, "carol  words")))
        assertEquals("Reposted a note", ByPersonRules.preview(note(bob, 1, content = "", kind = 6)))
        assertEquals("hi", ByPersonRules.preview(note(bob, 1)))
    }
}
