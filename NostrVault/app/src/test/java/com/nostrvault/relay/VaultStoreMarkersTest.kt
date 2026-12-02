package com.nostrvault.relay

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The Vault re-reads its store on the engine's stored-note lines (haven-go vault_markers.go; Apple #2932). */
class VaultStoreMarkersTest {
    /** The exact lines haven-go writes. */
    @Test
    fun `engine markers match`() {
        assertTrue(VaultStoreMarkers.matches("2026/12/02 21:40:00 📤 owner note stored kind=1 id=abc via=negentropy"))
        assertTrue(VaultStoreMarkers.matches("2026/12/02 21:40:01 🔄 sync round done"))
        assertFalse(VaultStoreMarkers.matches("📢 owner catch-up pull since 2026-12-02T20:00:00Z on 3 relays"))
        assertFalse(VaultStoreMarkers.matches("new kind 1 in your inbox"))
    }

    @Test
    fun `a polled batch with markers ticks once`() {
        val before = VaultStoreMarkers.tick.value
        LogStore().applyLines(
            listOf(
                "📤 owner note stored kind=1 id=a via=import",
                "📤 owner note stored kind=1 id=b via=import",
                "🔄 sync round done",
            ),
        )
        assertEquals(before + 1, VaultStoreMarkers.tick.value)
    }

    @Test
    fun `a batch without markers leaves the tick`() {
        val before = VaultStoreMarkers.tick.value
        LogStore().applyLines(listOf("INFO fine", "📢 owner catch-up pull since now on 3 relays"))
        assertEquals(before, VaultStoreMarkers.tick.value)
    }

    /** Your own notes are not inbox news: no red dot from a marker. */
    @Test
    fun `markers move no inbox tick`() {
        val before = RelayForegroundService.inboxActivityTick.value
        LogStore().applyLines(listOf("📤 owner note stored kind=1 id=c via=negentropy"))
        assertEquals(before, RelayForegroundService.inboxActivityTick.value)
    }
}
