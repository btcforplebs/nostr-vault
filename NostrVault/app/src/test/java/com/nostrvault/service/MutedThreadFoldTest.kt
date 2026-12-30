package com.nostrvault.service

import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.FeedThread
import com.nostrvault.data.model.FeedThreadGrouping
import com.nostrvault.data.model.MuteRules
import com.nostrvault.data.model.MutedThings
import com.nostrvault.data.model.MutedThreadFold
import com.nostrvault.data.model.ThreadReplyVisibility
import com.nostrvault.ui.components.RevealedMutedThreads
import com.nostrvault.ui.screens.ThreadMutedReveal
import com.nostrvault.ui.screens.ThreadMutes
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** One "Thread contains muted words" row per thread; Show opens it, muted people never (Logen 2026-12-30). */
class MutedThreadFoldTest {
    private val friend = "f".repeat(64)
    private val mutedPerson = "b".repeat(64)
    private val me = "a".repeat(64)
    private val rules = MuteRules(MutedThings(words = listOf("scruples"), hashtags = listOf("spam")))
    private val check = FeedMuteCheck(rules, setOf(me))
    private var clock = 1_700_000_000L

    private fun note(id: Char, parent: FeedNote? = null, content: String = "hello", by: String = friend, tags: List<List<String>> = emptyList()) =
        FeedNote.fromEvent(id.toString().repeat(64), by, content,
            tags + listOfNotNull(parent?.let { listOf("e", it.id, "", "reply") }), clock++, 1, null)

    /** A feed's cards, as the app builds them from its filtered notes and what it can look up. */
    private fun cards(vararg notes: FeedNote, known: List<FeedNote> = notes.toList()): List<FeedThread> {
        val blocked = setOf(mutedPerson)
        val find = { id: String -> known.firstOrNull { it.id == id } }
        val listed = notes.filter { it.pubkey !in blocked && !check.hidesOutright(it) }
        return FeedThreadGrouping.withoutBlocked(
            FeedThreadGrouping.build(listed) { check.asContext(find(it), blocked) }, blocked, check::hidesOutright, find)
    }

    private val root = note('0')
    private val first = note('1', root)
    private val worded = note('2', root, "Scruples!")
    private val answer = note('3', worded, by = me)
    private val deeper = note('4', answer)
    private val last = note('5', root)
    private val worded2 = note('6', last, "more scruples")

    private fun ids(vararg notes: FeedNote) = notes.map { it.id }.toSet()

    @Test fun `a first post with a muted word folds the whole thread, even when only a reply is in the feed`() {
        val start = note('7', content = "about scruples")
        val reply = note('8', start)
        val card = cards(reply, known = listOf(start, reply)).single()
        assertTrue(MutedThreadFold.of(card, check::hidesByWordOnly)!!.whole)
    }

    @Test fun `replies with a muted word and every answer under them are one row where the first would be`() {
        val card = cards(root, first, worded, answer, deeper, last, worded2).single()
        val fold = MutedThreadFold.of(card, check::hidesByWordOnly)!!
        assertFalse(fold.whole)
        assertEquals(ids(worded, answer, deeper, worded2), fold.hidden)
        assertEquals(1, fold.depth)
        assertEquals(1, fold.rowIndex(listOf(first.id, last.id)))
        // Folded to its latest replies, or with nothing readable after it.
        assertEquals(0, fold.rowIndex(listOf(last.id)))
        assertEquals(1, fold.rowIndex(listOf(first.id)))
    }

    @Test fun `a post alone, a clean thread and your own words need no row`() {
        assertNull(MutedThreadFold.of(cards(note('9', content = "scruples")).single(), check::hidesByWordOnly))
        assertNull(MutedThreadFold.of(cards(root, first).single(), check::hidesByWordOnly))
        assertNull(MutedThreadFold.of(cards(root, note('9', root, "my scruples", by = me)).single(), check::hidesByWordOnly))
    }

    @Test fun `Show never reveals a muted person in the feed`() {
        val theirs = note('9', root, "scruples", by = mutedPerson)
        val underTheirs = note('c', worded, "hi", by = mutedPerson)
        // What Show opens is the card's own posts: neither of theirs is among them.
        val card = cards(root, first, worded, theirs, underTheirs).single()
        assertEquals(ids(root, first, worded), card.entries.map { it.id }.toSet())
        assertTrue(cards(note('d', theirs), known = listOf(theirs)).none { thread -> thread.entries.any { it.note.pubkey == mutedPerson } })
        // Their post alone makes no row.
        assertNull(MutedThreadFold.of(cards(root, first, theirs).single(), check::hidesByWordOnly))
    }

    private fun mutes(revealed: Set<String> = emptySet()) = ThreadMutes(rules, setOf(me), setOf(mutedPerson)) { it in revealed }

    @Test fun `Show never reveals a muted person in an open thread`() {
        val theirs = note('9', root, "scruples", by = mutedPerson)
        val underTheirs = note('c', worded, "hi", by = mutedPerson)
        val spam = note('d', root, "scruples #spam", tags = listOf(listOf("t", "spam")))
        val pool = listOf(first, worded, theirs, underTheirs, spam)
        // The list Show opens in full.
        val opened = ThreadReplyVisibility.shown(root.id, pool) { n -> mutes().leavesOut(n) { id -> pool.firstOrNull { it.id == id }?.pubkey } }
        assertEquals(ids(first, worded), opened.map { it.id }.toSet())
        assertFalse(mutes().folds(theirs))
    }

    @Test fun `an open thread is cut at the first post above that holds a muted word`() {
        val start = note('7', content = "about scruples")
        val reply = note('8', start)
        assertEquals(0, mutes().cut(listOf(start, reply)))
        assertEquals(1, mutes().cut(listOf(root, worded, answer)))
        assertNull(mutes().cut(listOf(root, first)))
        // A post you showed on its own is not hidden again when you open it.
        assertNull(mutes(revealed = setOf(start.id)).cut(listOf(start, reply)))
    }

    @Test fun `an open thread's replies fold as the feed's do`() {
        val fold = mutes().fold(root.id, listOf(first, worded, answer, deeper, last, worded2))!!
        assertEquals(ids(worded, answer, deeper, worded2), fold.hidden)
        assertEquals(1, fold.rowIndex(listOf(first.id, last.id)))
        assertNull(mutes().fold(root.id, listOf(first, last)))
    }

    @Test fun `Show lasts until the thread is left`() {
        RevealedMutedThreads.reveal(root.id)
        val screen = ThreadMutedReveal()
        val chain = listOf(root.id, first.id)
        assertTrue(screen.isShown(chain))
        screen.keep(chain)
        screen.leave()
        assertFalse(RevealedMutedThreads.isRevealed(root.id))
        assertFalse(ThreadMutedReveal().isShown(chain))
        val other = ThreadMutedReveal()
        other.show()
        assertTrue(other.isShown(chain))
    }
}
