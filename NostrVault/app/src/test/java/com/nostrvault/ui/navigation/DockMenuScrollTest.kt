package com.nostrvault.ui.navigation

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The hold menu's edge scroll (DockMenuScroll): a held finger can't drag the
 * rows, so near the card's top or bottom edge they move under it instead.
 * Card 100..600 px, edge 36 px, at most 8 px a frame.
 */
class DockMenuScrollTest {
    private fun step(y: Float) = DockMenuAutoScroll.step(y, top = 100f, bottom = 600f, edgePx = 36f, maxStepPx = 8f)

    @Test fun middleOfTheCardScrollsNothing() {
        assertEquals(0f, step(350f))
        assertEquals(0f, step(136f))
        assertEquals(0f, step(564f))
    }

    @Test fun nearTheTopShowsRowsNearerTheTopFasterTheDeeper() {
        val light = step(130f)
        val deep = step(110f)
        assertTrue(light > 0f)
        assertTrue(deep > light)
        // At the edge and past it (above the card): full speed, never more.
        assertEquals(8f, step(100f))
        assertEquals(8f, step(20f))
    }

    @Test fun nearTheBottomScrollsBackDown() {
        assertTrue(step(580f) < 0f)
        assertEquals(-8f, step(600f))
        assertEquals(-8f, step(636f))
    }

    @Test fun backOnTheTabFarBelowScrollsNothing() {
        assertEquals(0f, step(700f))
    }

    @Test fun aCardTooShortForTwoEdgesNeverScrolls() {
        assertEquals(0f, DockMenuAutoScroll.step(50f, top = 100f, bottom = 160f, edgePx = 36f, maxStepPx = 8f))
        assertEquals(0f, DockMenuAutoScroll.step(50f, top = 0f, bottom = 0f, edgePx = 36f, maxStepPx = 8f))
    }
}
