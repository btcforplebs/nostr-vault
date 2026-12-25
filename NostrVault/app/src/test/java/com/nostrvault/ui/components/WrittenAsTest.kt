package com.nostrvault.ui.components

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** A message box belongs to the account it was written on until it is empty again (AN1 bugs 1 and 2). */
class WrittenAsTest {
    @Test fun `the account that starts typing owns the box until it is empty`() {
        var owner = WrittenAs.next("", "alice", hasContent = true)
        owner = WrittenAs.next(owner, "bob", hasContent = true)
        assertEquals("alice", owner)
        assertFalse(WrittenAs.mayGo(owner, "bob"))
        assertTrue("back on alice it may go", WrittenAs.mayGo(owner, "alice"))
        owner = WrittenAs.next(owner, "bob", hasContent = false)
        assertEquals("bob starts afresh", "bob", WrittenAs.next(owner, "bob", hasContent = true))
    }

    @Test fun `typed before the account loaded belongs to the one that loads`() {
        val owner = WrittenAs.next("", "", hasContent = true)
        assertEquals("alice", WrittenAs.next(owner, "alice", hasContent = true))
    }
}
