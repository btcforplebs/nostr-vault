package com.nostrvault.data.model

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Test

class MessageReactionsTest {
    private val msg = "ab".repeat(32)
    private val other = "cd".repeat(32)
    private val alice = "a1".repeat(32)
    private val bob = "b2".repeat(32)

    private fun r(id: String, who: String, content: String, at: Long = 1, target: String = msg) =
        MessageReaction(id, target, who, content, null, at)

    @Test
    fun `a kind 7 reacts to its last e tag`() {
        val tags = listOf(listOf("e", other), listOf("p", alice), listOf("e", msg), listOf("k", "14"))
        val got = MessageReactions.from(7, "r1", alice, "🔥", tags, 10)!!
        assertEquals(msg, got.target)
        assertEquals("🔥", got.content)
        assertNull(got.emojiUrl)
    }

    @Test
    fun `not a kind 7, or no event named, is not a reaction`() {
        assertNull(MessageReactions.from(9, "r1", alice, "+", listOf(listOf("e", msg)), 1))
        assertNull(MessageReactions.from(7, "r1", alice, "+", listOf(listOf("p", alice)), 1))
        assertNull(MessageReactions.from(7, "r1", alice, "+", listOf(listOf("e", "nothex")), 1))
    }

    @Test
    fun `a custom emoji keeps its shortcode and image`() {
        val tags = listOf(listOf("e", msg), listOf("emoji", "soapbox", "https://e.example/s.png"))
        val got = MessageReactions.from(7, "r1", alice, ":soapbox:", tags, 1)!!
        assertEquals(":soapbox:", got.content)
        assertEquals("https://e.example/s.png", got.emojiUrl)
    }

    @Test
    fun `the same id or the same person and emoji counts once`() {
        val one = MessageReactions.add(emptyList(), r("r1", alice, "🔥", at = 5))
        assertSame(one, MessageReactions.add(one, r("r1", alice, "🔥", at = 5)))
        assertSame(one, MessageReactions.add(one, r("r2", alice, "🔥", at = 4)))
        assertEquals(listOf("r3"), MessageReactions.add(one, r("r3", alice, "🔥", at = 6)).map { it.id })
    }

    @Test
    fun `a kind 5 takes back only its author's reactions`() {
        val list = listOf(r("r1", alice, "🔥"), r("r2", bob, "🔥"))
        assertEquals(listOf("r2"), MessageReactions.remove(list, alice, listOf("r1", "r2")).map { it.id })
        assertSame(list, MessageReactions.remove(list, alice, listOf("nope")))
    }

    @Test
    fun `chips count people per emoji, plus and heart are one, and mark yours`() {
        val heart = { s: String -> if (s == "+") "❤️" else s }
        val list = listOf(
            r("r1", alice, "+", 1), r("r2", bob, "❤️", 2), r("r3", bob, "🔥", 3), r("r4", alice, "👍", 4, target = other),
        )
        val chips = MessageReactions.chips(list, msg, me = alice, display = heart)
        assertEquals(listOf(ReactionChip("❤️", null, 2, true, listOf(alice, bob)), ReactionChip("🔥", null, 1, false, listOf(bob))), chips)
        assertEquals(setOf(msg, other), MessageReactions.chipsByTarget(list, alice, heart).keys)
    }

    @Test
    fun `who reacted lists each person once per emoji, you first, then first sent first`() {
        val carol = "c3".repeat(32)
        val list = listOf(
            r("r1", bob, "🔥", 1), r("r2", carol, "🔥", 2), r("r3", alice, "🔥", 3), r("r4", bob, "🔥", 4),
            r("r5", carol, "👍", 5), r("r6", alice.uppercase(), "👍", 6),
        )
        val chips = MessageReactions.chips(list, msg, me = alice)
        assertEquals(listOf(bob, carol, alice), chips.first { it.content == "🔥" }.reactors)
        val rows = MessageReactions.reactorRows(chips, me = alice.uppercase())
        assertEquals(listOf("🔥", "👍"), rows.map { it.first.content })
        assertEquals(listOf(alice, bob, carol), rows[0].second)
        assertEquals(listOf(alice, carol), rows[1].second)
        // Someone else's view: no "You" row moves up.
        assertEquals(listOf(bob, carol, alice), MessageReactions.reactorRows(chips, me = "d4".repeat(32))[0].second)
    }

    @Test
    fun `addAll keeps what add one at a time keeps, in the same order`() {
        val rnd = java.util.Random(7)
        val whos = listOf(alice, bob)
        val texts = listOf("+", "🔥", "-")
        val targets = listOf(msg, other)
        repeat(200) { round ->
            val start = (0 until rnd.nextInt(6)).fold(emptyList<MessageReaction>()) { acc, n ->
                MessageReactions.add(acc, r("s$round-$n", whos[rnd.nextInt(2)], texts[rnd.nextInt(3)], rnd.nextInt(9).toLong(), targets[rnd.nextInt(2)]))
            }
            // Repeats on purpose: the same id twice, and an id already in the list.
            val incoming = (0 until rnd.nextInt(12)).map { n ->
                val id = if (rnd.nextInt(5) == 0 && start.isNotEmpty()) start[rnd.nextInt(start.size)].id else "i$round-${rnd.nextInt(8)}"
                r(id, whos[rnd.nextInt(2)], texts[rnd.nextInt(3)], rnd.nextInt(9).toLong(), targets[rnd.nextInt(2)])
            }
            val oneByOne = incoming.fold(start) { acc, x -> MessageReactions.add(acc, x) }
            assertEquals("round $round", oneByOne, MessageReactions.addAll(start, incoming))
        }
    }

    @Test
    fun `addAll with nothing new returns the list itself`() {
        val list = listOf(r("r1", alice, "+", 5))
        assertSame(list, MessageReactions.addAll(list, listOf(r("r1", alice, "+", 5), r("r2", alice, "+", 4))))
        assertSame(list, MessageReactions.addAll(list, emptyList()))
    }
}

class GroupReactionFilterTest {
    @Test
    fun `group reactions are asked for by kind 7 and the group's h`() {
        val ref = com.nostrvault.data.model.groups.GroupRef.make("wss://groups.example", "abc").refOrNull()!!
        val f = com.nostrvault.data.model.groups.GroupFrames.reactionFilter(ref)
        // 7 reactions, 5 their take-backs, 9005 an admin deleting a message (GroupAdmin).
        assertEquals("[7,5,9005]", f["kinds"].toString())
        assertEquals("[\"abc\"]", f["#h"].toString())
    }
}

class MessageReactionUndoTest {
    private val msg = "ab".repeat(32)
    private val alice = "a1".repeat(32)
    private val heart = { s: String -> if (s == "+") "❤️" else s }

    @Test
    fun `picking the emoji you sent takes it back, plus and heart are one`() {
        val list = listOf(MessageReaction("r1", msg, alice, "+", null, 1))
        assertEquals("r1", MessageReactions.mine(list, msg, alice, "❤️", heart)?.id)
        assertNull(MessageReactions.mine(list, msg, alice, "🔥", heart))
        assertNull(MessageReactions.mine(list, msg, "b2".repeat(32), "❤️", heart))
    }

    @Test
    fun `a custom chip sends its NIP-30 tag again, a unicode one none`() {
        assertEquals(listOf("emoji", "soapbox", "https://e.example/s.png"),
            MessageReactions.emojiTag(ReactionChip(":soapbox:", "https://e.example/s.png", 1, false)))
        assertNull(MessageReactions.emojiTag(ReactionChip("🔥", null, 1, false)))
    }

}
