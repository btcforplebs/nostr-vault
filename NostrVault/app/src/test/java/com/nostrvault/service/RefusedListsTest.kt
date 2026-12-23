package com.nostrvault.service

import org.junit.Assert.assertEquals
import org.junit.Test

/** Follow lists every relay refused, and the real list under them (Tron, #4130 and #4135). */
class RefusedListsTest {
    private fun copy(at: Long) = ContactManager.ListCopy("me", listOf(listOf("p", "$at")), "", at)

    @Test
    fun `two refused edits in a row go back to the list before both`() {
        val lists = RefusedLists()
        lists.refused(copy(3), copy(2))
        assertEquals(copy(2), lists.settled(copy(3)))
        lists.refused(copy(2), copy(1))
        assertEquals(copy(1), lists.settled(copy(3)))
        assertEquals(copy(4), lists.settled(copy(4)))
        assertEquals(null, lists.settled(null))
    }
}
