package com.nostrvault.data.model.groups

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** What a group preview shows and offers (one-tap Join part 1). */
class GroupPreviewFactsTest {
    private val ref = GroupRef("wss://groups.example.com", "g1")
    private fun info(closed: Boolean, private: Boolean = false) =
        GroupInfo(ref, "Runners", "https://x.example/p.jpg", "We run", private, closed)
    private fun m(c: Char) = GroupMember(c.toString().repeat(64), emptyList())

    @Test fun openGroupIsOneJoin() {
        val f = GroupPreviewFacts.of(ref, info(closed = false), listOf(m('a')), true, null, emptyList())
        assertEquals(GroupPreviewFacts.Kind.OPEN, f.kind)
        assertEquals(GroupPreviewFacts.Actions(join = true), GroupPreviewFacts.actions(f.kind, requested = false, canSign = true))
    }

    @Test fun closedOrHiddenOffersCodeAndRequest() {
        val closed = GroupPreviewFacts.of(ref, info(closed = true), null, true, null, emptyList())
        assertEquals(GroupPreviewFacts.Actions(code = true, request = true), GroupPreviewFacts.actions(closed.kind, false, true))
        assertNull("members hidden", closed.members)
        assertEquals("Members hidden by the relay", GroupPreviewFacts.membersLine(closed.members))
        val hidden = GroupPreviewFacts.of(ref, null, null, true, "restricted", emptyList())
        assertEquals(GroupPreviewFacts.Kind.UNKNOWN, hidden.kind)
        assertFalse(hidden.loading)
        assertEquals("g1", hidden.name)
        assertEquals(GroupPreviewFacts.Actions(code = true, request = true), GroupPreviewFacts.actions(hidden.kind, false, true))
    }

    @Test fun waitingRequestAndReadOnlyReplaceTheButtons() {
        assertEquals(GroupPreviewFacts.Actions(waiting = true), GroupPreviewFacts.actions(GroupPreviewFacts.Kind.CLOSED, true, true))
        assertEquals(GroupPreviewFacts.Actions(readOnly = true), GroupPreviewFacts.actions(GroupPreviewFacts.Kind.OPEN, true, false))
    }

    @Test fun followsInItAreCountedAndCappedAtThreeFaces() {
        val members = listOf(m('a'), m('b'), m('c'), m('d'), m('e'))
        val f = GroupPreviewFacts.of(ref, info(false), members, true, null, listOf("a", "c", "d", "e", "z").map { it.repeat(64) })
        assertEquals(4, f.followCount)
        assertEquals(3, f.follows.size)
        assertEquals("4 people you follow are here", GroupPreviewFacts.followLine(f.followCount))
        assertEquals("1 person you follow is here", GroupPreviewFacts.followLine(1))
        assertTrue(GroupPreviewFacts.of(ref, null, null, false, null, emptyList()).loading)
    }
}
