package com.nostrvault.ui.navigation

import androidx.compose.ui.unit.dp
import org.junit.Assert.assertEquals
import org.junit.Test

class VoiceBarInsetTest {
    private val bar = FloatingButtonRow.miniPlayerHeight

    @Test fun noBarNoLift() {
        assertEquals(0.dp, VoiceBarInset.height(false))
    }

    @Test fun barLiftsByItsHeightAndGap() {
        assertEquals(bar + VoiceBarInset.stackGap, VoiceBarInset.height(true))
    }

    @Test fun stackAboveRowCountsEachBar() {
        assertEquals(0.dp, VoiceBarInset.stackAboveRow(music = false, voice = false))
        assertEquals(bar, VoiceBarInset.stackAboveRow(music = true, voice = false))
        assertEquals(bar, VoiceBarInset.stackAboveRow(music = false, voice = true))
        assertEquals(bar * 2 + VoiceBarInset.stackGap, VoiceBarInset.stackAboveRow(music = true, voice = true))
    }
}
