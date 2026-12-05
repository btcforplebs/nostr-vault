package com.nostrvault.ui.screens

import org.junit.Assert.assertEquals
import org.junit.Test

class VaultVisitMarkTest {
    private val seen = HashMap<String, Long>()
    private val mark = VaultVisitMark { hex, now -> (seen[hex] ?: 0L).also { seen[hex] = now } }

    @Test fun `arriving marks lines newer than the last visit`() {
        seen["a"] = 100
        mark.visit("a", arriving = true, now = 500)
        assertEquals(100L, mark.unreadSince)
        assertEquals(500L, seen["a"])
    }

    @Test fun `a first visit marks nothing new`() {
        mark.visit("a", arriving = true, now = 500)
        assertEquals(500L, mark.unreadSince)
    }

    // V-D6: switching account while the Vault list is on screen.
    @Test fun `a switch on screen marks the new account's lines since its last visit`() {
        seen["a"] = 100
        seen["b"] = 200
        mark.visit("a", arriving = true, now = 500)
        mark.switched(from = "a", to = "b", now = 600)
        assertEquals(200L, mark.unreadSince)
        assertEquals(600L, seen["b"])
        // The old account was seen up to the switch.
        assertEquals(600L, seen["a"])
    }

    @Test fun `a switch off screen clears the mark and moves no one's seen time`() {
        seen["a"] = 100
        seen["b"] = 200
        mark.visit("a", arriving = true, now = 500)
        mark.visit("a", arriving = false, now = 550)
        mark.switched(from = "a", to = "b", now = 600)
        assertEquals(Long.MAX_VALUE, mark.unreadSince)
        assertEquals(200L, seen["b"])
        assertEquals(550L, seen["a"])
        mark.visit("b", arriving = true, now = 700)
        assertEquals(200L, mark.unreadSince)
    }
}
