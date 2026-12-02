package com.nostrvault.service.music

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class MusicTickTest {
    @Test fun `a live stream has no position tick`() {
        assertNull(MusicTick.delayMs(isLive = true, appInForeground = true))
        assertNull(MusicTick.delayMs(isLive = true, appInForeground = false))
    }

    @Test fun `on screen a song ticks twice a second`() {
        assertEquals(500L, MusicTick.delayMs(isLive = false, appInForeground = true))
    }

    @Test fun `in the background a song ticks only as often as its place is written`() {
        assertEquals(10_000L, MusicTick.delayMs(isLive = false, appInForeground = false))
    }
}
