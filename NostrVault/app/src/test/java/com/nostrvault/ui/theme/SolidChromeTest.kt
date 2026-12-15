package com.nostrvault.ui.theme

import androidx.compose.ui.graphics.Color
import com.nostrvault.relay.HavenConfig
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test

class SolidChromeTest {
    @After
    fun reset() {
        AppPalette.light = false
        SolidChrome.on = false
    }

    @Test
    fun offByDefault() {
        assertFalse(HavenConfig().solidButtons)
        assertFalse(SolidChrome.on)
    }

    @Test
    fun fillIsWhiteInLightAndRaisedGreyOnBlack() {
        AppPalette.light = true
        assertEquals(Color.White, SolidChrome.fill)
        AppPalette.light = false
        assertEquals(Color(0xFF2A2A2D), SolidChrome.fill)
    }

    @Test
    fun edgeIsOpaqueEnoughToHoldTheShape() {
        AppPalette.light = true
        assertEquals(0.22f, SolidChrome.edge.alpha, 0.01f)
        AppPalette.light = false
        assertEquals(0.24f, SolidChrome.edge.alpha, 0.01f)
    }
}
