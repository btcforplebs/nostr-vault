package com.nostrvault.ui.screens.music

import org.junit.Assert.assertEquals
import org.junit.Test

/** Song and podcast clocks: m:ss under an hour, h:mm:ss from an hour up (Logen: 70:00 must read 1:10:00). */
class MusicTimeTest {
    @Test fun formatTimeSwitchesToHoursAtOneHour() {
        assertEquals("3:05", formatTime(185))
        assertEquals("59:59", formatTime(3_599))
        assertEquals("1:00:00", formatTime(3_600))
        assertEquals("1:10:00", formatTime(4_200))
    }
}
