package com.nostrvault.ui.screens.feed

import org.junit.Assert.assertEquals
import org.junit.Test

/** Same words as iOS and web (Tod 2026-12-10). */
class PublicFallbackCardTest {
    @Test
    fun `card text`() {
        assertEquals(
            "117 people you follow have no relay list. Look for their notes on public relays?",
            publicFallbackCardText(117),
        )
        assertEquals(
            "1 person you follow has no relay list. Look for their notes on public relays?",
            publicFallbackCardText(1),
        )
    }
}
