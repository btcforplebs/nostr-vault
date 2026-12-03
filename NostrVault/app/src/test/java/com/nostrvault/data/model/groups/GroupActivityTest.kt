package com.nostrvault.data.model.groups

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class GroupActivityTest {
    private val me = "e0".repeat(32)
    private val a = "a1".repeat(32)
    private val b = "b2".repeat(32)
    private val c = "c3".repeat(32)
    private val now = 1_700_000_000L

    private fun m(id: String, who: String, at: Long) = GroupMessage(id, who, "x", at, 9, who == me)

    @Test
    fun `who posted in the last ten minutes, newest first, once each, never you`() {
        val msgs = listOf(
            m("1", c, now - 601), // too old
            m("2", a, now - 500),
            m("3", b, now - 300),
            m("4", me, now - 10),
            m("5", a, now - 5),
        )
        assertEquals(listOf(a, b), GroupActivity.activeRecently(msgs, now, me))
    }

    @Test
    fun `exactly ten minutes ago still counts, nobody means nothing`() {
        assertEquals(listOf(a), GroupActivity.activeRecently(listOf(m("1", a, now - 600)), now, me))
        assertEquals(emptyList<String>(), GroupActivity.activeRecently(emptyList(), now, me))
    }

    @Test
    fun `the line names two, then counts the rest`() {
        assertNull(GroupActivity.line(emptyList()))
        assertEquals("Active recently · Ann", GroupActivity.line(listOf("Ann")))
        assertEquals("Active recently · Ann, Bo", GroupActivity.line(listOf("Ann", "Bo")))
        assertEquals("Active recently · Ann, Bo +2", GroupActivity.line(listOf("Ann", "Bo", "Cy", "Di")))
    }
}
