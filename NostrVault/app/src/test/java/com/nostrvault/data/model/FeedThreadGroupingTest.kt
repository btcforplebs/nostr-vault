package com.nostrvault.data.model

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Date

/** Mirrors iOS `FeedThreadGroupingTests.swift`. */
class FeedThreadGroupingTest {

    /** Builds a minimal [FeedNote] fixture, mirroring the Swift `TestNote` helper. */
    private fun note(
        id: String,
        seconds: Long,
        parent: String? = null,
        root: String? = null,
        author: String = "alice",
    ): FeedNote {
        val tags = buildList {
            if (root != null) add(listOf("e", root, "", "root"))
            if (parent != null && parent != root) add(listOf("e", parent, "", "reply"))
        }
        return FeedNote(
            id = id,
            pubkey = author,
            content = "",
            createdAt = Date(seconds * 1000),
            tags = tags,
            kind = 1,
            repostedBy = null,
            isReply = parent != null,
            replyToPubkey = null,
            parentEventId = parent,
            mediaURLs = emptyList(),
            linkURLs = emptyList(),
            quotedEventIds = emptyList(),
            repostedEventId = null,
        )
    }

    private fun ids(thread: FeedThread): List<String> = thread.entries.map { it.id }
    private fun depths(thread: FeedThread): List<Int> = thread.entries.map { it.depth }

    /**
     * Popular and Global: the feed's posts come first, their fetched replies
     * after them. A fresh reply on a low post must not lift it above the top
     * one. iOS: testKeepFeedOrderKeepsTheRankingDespiteNewerReplies.
     */
    @Test
    fun `keepFeedOrder keeps the ranking despite newer replies`() {
        val notes = listOf(
            note("top", 100),
            note("second", 200),
            note("reply", 900, parent = "second", root = "second", author = "bob"),
        )

        val ranked = FeedThreadGrouping.build(notes, keepFeedOrder = true)
        assertEquals(listOf("top", "second"), ranked.map { it.rootId })
        assertEquals(listOf("reply"), ranked[1].replies.map { it.id })

        // Without it, the reply's activity reorders them.
        assertEquals(listOf("second", "top"), FeedThreadGrouping.build(notes).map { it.rootId })
    }

    @Test
    fun `standalone notes each become their own thread`() {
        val notes = listOf(note("b", 200), note("a", 100))
        val threads = FeedThreadGrouping.build(notes)

        assertEquals(listOf("b", "a"), threads.map { it.rootId })
        assertEquals(listOf(1, 1), threads.map { it.entries.size })
        assertTrue(threads.all { it.replies.isEmpty() })
    }

    @Test
    fun `replies collapse into the root thread in reading order`() {
        val notes = listOf(
            note("r3", 400, parent = "root", root = "root", author = "carol"),
            note("r2", 300, parent = "r1", root = "root", author = "bob"),
            note("r1", 200, parent = "root", root = "root", author = "bob"),
            note("root", 100),
        )

        val threads = FeedThreadGrouping.build(notes)

        assertEquals(1, threads.size)
        val thread = threads[0]
        assertEquals("root", thread.rootId)
        assertEquals("root", thread.root?.id)
        assertEquals(listOf("root", "r1", "r2", "r3"), ids(thread))
        assertEquals(listOf(0, 1, 2, 1), depths(thread))
        assertEquals(listOf("r1", "r2", "r3"), thread.replies.map { it.id })
    }

    @Test
    fun `threads sort by latest activity not root age`() {
        val notes = listOf(
            note("fresh", 500),
            note("reply", 900, parent = "old", root = "old", author = "bob"),
            note("old", 100),
        )

        val threads = FeedThreadGrouping.build(notes)

        assertEquals(listOf("old", "fresh"), threads.map { it.rootId })
        assertEquals(Date(900_000), threads[0].latestActivity)
    }

    @Test
    fun `missing root is resolved through the callback`() {
        val missingRoot = note("root", 100)
        val notes = listOf(note("r1", 200, parent = "root", root = "root", author = "bob"))

        val threads = FeedThreadGrouping.build(notes) { id -> if (id == "root") missingRoot else null }

        assertEquals(1, threads.size)
        assertEquals("root", threads[0].root?.id)
        assertEquals(listOf("root", "r1"), ids(threads[0]))
        assertEquals(listOf(0, 1), depths(threads[0]))
    }

    @Test
    fun `unresolvable root still groups its replies together`() {
        val notes = listOf(
            note("r2", 300, parent = "r1", root = "ghost", author = "bob"),
            note("r1", 200, parent = "ghost", root = "ghost", author = "bob"),
        )

        val threads = FeedThreadGrouping.build(notes)

        assertEquals(1, threads.size)
        assertEquals("ghost", threads[0].rootId)
        assertNull(threads[0].root)
        assertEquals(listOf("r1", "r2"), ids(threads[0]))
        // Without a root to sit at depth 0, its replies start the indentation.
        assertEquals(listOf(1, 2), depths(threads[0]))
        assertEquals(listOf("r1", "r2"), threads[0].replies.map { it.id })
    }

    @Test
    fun `indentation stops at max depth`() {
        val notes = mutableListOf(note("n0", 0))
        for (i in 1..(FeedThreadGrouping.MAX_DEPTH + 3)) {
            notes.add(note("n$i", i.toLong(), parent = "n${i - 1}", root = "n0"))
        }

        val threads = FeedThreadGrouping.build(notes.reversed())

        assertEquals(1, threads.size)
        val observed = depths(threads[0])
        assertEquals(0, observed.first())
        assertEquals(FeedThreadGrouping.MAX_DEPTH, observed.max())
        // Every note is still present — capping indents, it never drops replies.
        assertEquals(notes.size, observed.size)
    }

    @Test
    fun `cycle does not hang`() {
        // A malformed pair that each claim the other as parent must terminate.
        val notes = listOf(
            note("a", 100, parent = "b"),
            note("b", 200, parent = "a"),
        )

        val threads = FeedThreadGrouping.build(notes)

        assertFalse(threads.isEmpty())
        val total = threads.sumOf { it.entries.size }
        assertEquals(2, total)
    }

    @Test
    fun `latest replies keeps the newest in reading order`() {
        // Reading order is r1, r1a, r2, r2a, r3; the three newest are r2a, r1a, r3.
        val notes = listOf(
            note("r2a", 600, parent = "r2", root = "root"),
            note("r1a", 500, parent = "r1", root = "root"),
            note("r3", 400, parent = "root", root = "root"),
            note("r2", 300, parent = "root", root = "root"),
            note("r1", 200, parent = "root", root = "root"),
            note("root", 100),
        )
        val thread = FeedThreadGrouping.build(notes)[0]

        assertEquals(listOf("r1", "r1a", "r2", "r2a", "r3"), thread.replies.map { it.id })
        // Each picked reply brings its parent, so r1 and r2 show too.
        assertEquals(listOf("r1", "r1a", "r2", "r2a", "r3"), thread.latestReplies(3).map { it.id })
        assertEquals(thread.replies.map { it.id }, thread.latestReplies(5).map { it.id })
    }

    /**
     * Logen 12-14 (Kamo's thread): a new reply whose parent the feed never
     * loaded was drawn last, after the root's whole reply tree, so it read as
     * the newest answer to the root. It now sits among the root's own replies
     * by time, and the card is told to fetch its parent.
     */
    @Test
    fun `reply with a missing parent sits among the root's replies by time`() {
        val notes = listOf(
            note("cat", 500, parent = "catstr", root = "root", author = "darth"),
            note("logen", 450, parent = "lost", root = "root"),
            note("lost", 400, parent = "root", root = "root", author = "il"),
            note("early", 200, parent = "root", root = "root", author = "bob"),
            note("root", 100, author = "kamo"),
        )
        val thread = FeedThreadGrouping.build(notes)[0]

        assertEquals(listOf("root", "early", "lost", "logen", "cat"), ids(thread))
        assertEquals(listOf(0, 1, 1, 2, 1), depths(thread))
        assertEquals(listOf("catstr"), thread.missingParentIds)

        // Before the cat reply's parent loads it is ordered by time; one
        // older than the il branch now goes before it, not after.
        val older = FeedThreadGrouping.build(notes.map {
            if (it.id == "cat") it.copy(createdAt = Date(300_000)) else it
        })[0]
        assertEquals(listOf("root", "early", "cat", "lost", "logen"), ids(older))
    }

    @Test
    fun `fetched parent puts the reply under it and in the fold`() {
        val notes = listOf(
            note("cat", 500, parent = "catstr", root = "root", author = "darth"),
            note("logen", 450, parent = "lost", root = "root"),
            note("lost", 400, parent = "root", root = "root", author = "il"),
            note("catstr", 150, parent = "root", root = "root", author = "kamo"),
            note("early", 120, parent = "root", root = "root", author = "bob"),
            note("root", 100, author = "kamo"),
        )
        val thread = FeedThreadGrouping.build(notes)[0]

        assertEquals(listOf("root", "early", "catstr", "cat", "lost", "logen"), ids(thread))
        assertEquals(listOf(0, 1, 1, 2, 1, 2), depths(thread))
        assertTrue(thread.missingParentIds.isEmpty())
        // The 3 newest are cat, logen, lost; cat's parent catstr shows with it.
        assertEquals(listOf("catstr", "cat", "lost", "logen"), thread.latestReplies(3).map { it.id })
    }

    @Test
    fun `missing root is not a missing parent`() {
        val notes = listOf(note("r1", 200, parent = "root", root = "root", author = "bob"))
        assertTrue(FeedThreadGrouping.build(notes)[0].missingParentIds.isEmpty())
    }

    @Test
    fun `empty feed produces no threads`() {
        assertTrue(FeedThreadGrouping.build(emptyList()).isEmpty())
    }

    @Test
    fun `fetched root shows when the reply's parent is missing`() {
        // r answers p, which no relay returned; r's NIP-10 root tag names
        // "root", which was fetched. The root is no ancestor of anything in
        // the pool, so the parent walk alone never added it and the card said
        // "Loading the start of this thread…" with the root already cached.
        val root = note("root", 100, author = "dave")
        val notes = listOf(note("r", 300, parent = "p", root = "root", author = "bob"))

        val threads = FeedThreadGrouping.build(notes) { id -> if (id == "root") root else null }

        assertEquals(1, threads.size)
        assertEquals("root", threads[0].rootId)
        assertEquals("root", threads[0].root?.id)
        assertEquals(listOf("root", "r"), ids(threads[0]))
        assertEquals(listOf(0, 1), depths(threads[0]))
    }

    // ── replyTree (the thread view's condensed replies) ──

    @Test
    fun `reply tree is depth first oldest first`() {
        val pool = listOf(
            note("b", 20, parent = "focus"),
            note("a", 10, parent = "focus"),
            note("a2", 40, parent = "a"),
            note("a1", 30, parent = "a"),
            note("other", 5, parent = "elsewhere"),
        )
        val tree = FeedThreadGrouping.replyTree("focus", pool)
        assertEquals(listOf("a", "a1", "a2", "b"), tree.map { it.id })
        assertEquals(listOf(1, 2, 2, 1), tree.map { it.depth })
    }

    @Test
    fun `reply tree caps depth and survives cycles`() {
        val pool = mutableListOf(note("r1", 1, parent = "focus"))
        for (i in 2..7) pool.add(note("r$i", i.toLong(), parent = "r${i - 1}"))
        pool.add(note("focus", 0, parent = "r7")) // a cycle back to the top
        val tree = FeedThreadGrouping.replyTree("focus", pool)
        assertEquals(7, tree.size)
        assertEquals(FeedThreadGrouping.MAX_DEPTH, tree.maxOf { it.depth })
    }
}
