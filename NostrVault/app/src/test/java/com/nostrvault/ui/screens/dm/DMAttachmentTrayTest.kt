package com.nostrvault.ui.screens.dm

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class DMAttachmentTrayTest {
    private val discarded = mutableListOf<String>()
    private val tray = DMAttachmentTray<String> { discarded += it }
    private fun media() = tray.items.value.map { it.media }

    @Test fun `adds in order up to ten and discards the rest`() {
        assertEquals(8, tray.add((1..8).map { "p$it" }, nip04 = false))
        assertEquals(2, tray.add(listOf("a", "b", "c"), nip04 = false))
        assertEquals((1..8).map { "p$it" } + listOf("a", "b"), media())
        assertEquals("the one that didn't fit is cleaned up", listOf("c"), discarded)
        assertEquals(0, tray.room(nip04 = false))
    }

    @Test fun `NIP-04 replaces`() {
        tray.add(listOf("a"), nip04 = true)
        tray.add(listOf("b", "c"), nip04 = true)
        assertEquals(listOf("b"), media())
        assertEquals(listOf("a", "c"), discarded)
    }

    @Test fun `failures mark, clear and leave sent ones off`() {
        tray.add(listOf("a", "b", "c"), nip04 = false)
        val (a, b, c) = tray.items.value
        tray.sent(a.id)
        tray.markFailed(b.id, "Upload failed")
        tray.sent(c.id)
        assertEquals(listOf("b"), media())
        assertEquals("Upload failed", tray.items.value.single().failure)
        assertTrue("sent ones are the sender's to delete", discarded.isEmpty())
        tray.clearFailures()
        assertEquals(null, tray.items.value.single().failure)
    }

    @Test fun `remove and discardAll clean up`() {
        tray.add(listOf("a", "b"), nip04 = false)
        tray.remove(tray.items.value.first().id)
        assertEquals(listOf("b"), media())
        tray.discardAll()
        assertTrue(tray.isEmpty)
        assertEquals(listOf("a", "b"), discarded)
    }
}
