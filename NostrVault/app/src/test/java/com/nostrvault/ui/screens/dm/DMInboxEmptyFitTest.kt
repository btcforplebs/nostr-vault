package com.nostrvault.ui.screens.dm

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class DMInboxEmptyFitTest {
    @Test
    fun `a small phone keeps the words and drops the glyph, and so does large text`() {
        assertFalse(DMInboxEmptyFit.showsGlyph(640, 1f))
        assertTrue(DMInboxEmptyFit.showsGlyph(800, 1f))
        assertFalse(DMInboxEmptyFit.showsGlyph(800, 1.5f))
    }
}
