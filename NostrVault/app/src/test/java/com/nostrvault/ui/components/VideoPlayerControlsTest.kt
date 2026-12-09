package com.nostrvault.ui.components

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The full-screen video player's jumps and speeds (iOS VideoPlayerControlsTests). */
class VideoPlayerControlsTest {

    @Test fun speedsAreApplesVideoList() {
        assertEquals(listOf(0.5f, 1f, 1.25f, 1.5f, 2f), VideoPlayerControls.speeds)
    }

    @Test fun speedLabels() {
        assertEquals("0.5×", VideoPlayerControls.speedLabel(0.5f))
        assertEquals("1×", VideoPlayerControls.speedLabel(1f))
        assertEquals("1.25×", VideoPlayerControls.speedLabel(1.25f))
        assertEquals("2×", VideoPlayerControls.speedLabel(2f))
    }

    @Test fun aSpeedOffTheListPlaysAt1x() {
        assertEquals(1f, VideoPlayerControls.clampedSpeed(1.75f))
        assertEquals(0.5f, VideoPlayerControls.clampedSpeed(0.5f))
    }

    @Test fun jumpsAreTenSeconds() {
        assertEquals(10.0, VideoPlayerControls.JUMP_SECONDS, 0.0)
        assertEquals(40_000L, VideoPlayerControls.jumpTarget(30_000, forward = true, durationMs = 60_000))
        assertEquals(20_000L, VideoPlayerControls.jumpTarget(30_000, forward = false, durationMs = 60_000))
    }

    @Test fun jumpsStopAtEitherEnd() {
        assertEquals(0L, VideoPlayerControls.jumpTarget(4_000, forward = false, durationMs = 60_000))
        assertEquals(60_000L, VideoPlayerControls.jumpTarget(55_000, forward = true, durationMs = 60_000))
    }

    @Test fun anUnknownLengthOnlyStopsAtTheStart() {
        assertEquals(15_000L, VideoPlayerControls.jumpTarget(5_000, forward = true, durationMs = 0))
        assertEquals(0L, VideoPlayerControls.jumpTarget(-1, forward = false, durationMs = 0))
    }

    @Test fun liveLeavesOutSpeedAndJumps() {
        assertFalse(VideoPlayerControls.showsSpeedAndJumps(isLive = true))
        assertTrue(VideoPlayerControls.showsSpeedAndJumps(isLive = false))
    }

    /** m:ss under an hour, h:mm:ss from an hour up (Logen: 70:00 must read 1:10:00). */
    @Test fun clockSwitchesToHoursAtOneHour() {
        assertEquals("0:00", VideoPlayerControls.clock(-5))
        assertEquals("59:59", VideoPlayerControls.clock(3_599_000))
        assertEquals("1:00:00", VideoPlayerControls.clock(3_600_000))
        assertEquals("1:10:00", VideoPlayerControls.clock(4_200_000))
        assertEquals("1:10:00", formatPlayerTime(4_200_000))
        assertEquals("+1:10:00 / 1:10:05", VideoSwipeSeekRules.label(5_000, 4_205_000))
    }
}
