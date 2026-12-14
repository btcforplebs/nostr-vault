package com.nostrvault.service

import com.nostrvault.data.model.FeedMode
import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.MuteRules
import com.nostrvault.data.model.MutedThings
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * A note hidden only by a muted word stays in the feed as a "Hidden: muted
 * word" line with Show; a muted person, thread or hashtag hides it outright,
 * even when it also holds a muted word (Logen 2026-12-13 61e5f4b6).
 */
class MutedWordShowTest {
    private val friend = "f".repeat(64)
    private val mutedPerson = "b".repeat(64)
    private val me = "a".repeat(64)
    private val mutedThread = "c".repeat(64)
    private val rules = MuteRules(MutedThings(words = listOf("scruples"), hashtags = listOf("spam"), threads = listOf(mutedThread)))
    private val check = FeedMuteCheck(rules, setOf(me))

    private fun note(id: Char, pubkey: String, content: String, tags: List<List<String>> = emptyList()) =
        FeedNote.fromEvent(id.toString().repeat(64), pubkey, content, tags, 1_700_000_000L, 1, null)

    private val wordOnly = note('1', friend, "Buy Scruples now!")
    private val wordFromMutedPerson = note('2', mutedPerson, "Buy scruples now!")
    private val wordInMutedThread = note('3', friend, "more scruples", listOf(listOf("e", mutedThread, "", "root")))
    private val wordWithMutedHashtag = note('4', friend, "scruples #spam", listOf(listOf("t", "spam")))
    private val threadOnly = note('5', friend, "hello", listOf(listOf("e", mutedThread, "", "root")))
    private val plain = note('6', friend, "hello")
    private val mine = note('7', me, "my scruples")

    private fun feed(vararg notes: FeedNote) = FeedFilterEngine.filterFeedNotes(
        notes = notes.toList(), mode = FeedMode.FOLLOWING, blocked = setOf(mutedPerson),
        showReposts = true, showReplies = true, followedPubkeys = setOf(friend, mutedPerson, me),
        wotPubkeys = emptySet(), mutes = rules, ownPubkeys = setOf(me),
    ).map { it.id }

    @Test fun `word only is kept in the feed and drawn as a line`() {
        assertEquals(listOf(wordOnly.id), feed(wordOnly))
        assertTrue(check.hidesByWordOnly(wordOnly))
        assertTrue(check.hides(wordOnly))
    }

    @Test fun `a muted person stays fully hidden even with a muted word`() {
        assertEquals(emptyList<String>(), feed(wordFromMutedPerson))
    }

    @Test fun `a muted thread or hashtag stays fully hidden even with a muted word`() {
        assertEquals(emptyList<String>(), feed(wordInMutedThread, wordWithMutedHashtag, threadOnly))
        assertFalse(check.hidesByWordOnly(wordInMutedThread))
        assertFalse(check.hidesByWordOnly(wordWithMutedHashtag))
        assertFalse(check.hidesByWordOnly(threadOnly))
    }

    @Test fun `plain notes and your own notes get no line`() {
        assertEquals(listOf(plain.id, mine.id).sorted(), feed(plain, mine).sorted())
        assertFalse(check.hidesByWordOnly(plain))
        assertFalse(check.hidesByWordOnly(mine))
    }
}
