package com.nostrvault.ui.screens.groups

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * The voice bar's count line. pyramid never publishes a 39004, so "no one
 * listed" must not read as an empty room: no line, the bar just says
 * "Voice room" (web twin #2982).
 */
class GroupVoiceCountLineTest {
    @Test fun noOneListedShowsNoLine() {
        assertNull(GroupVoiceViewModel.countLine(0))
    }

    @Test fun listedPeopleAreCounted() {
        assertEquals("1 in the room", GroupVoiceViewModel.countLine(1))
        assertEquals("3 in the room", GroupVoiceViewModel.countLine(3))
    }
}
