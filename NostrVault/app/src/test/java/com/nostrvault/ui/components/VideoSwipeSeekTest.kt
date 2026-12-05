package com.nostrvault.ui.components

import org.junit.Assert.assertEquals
import org.junit.Test

/** Swipe sideways to seek: which rule, how far, and the pill (plan RESEARCH/NV_VIDEO_CONTROLS_2026_12_05.md). */
class VideoSwipeSeekTest {
    private val rules = VideoSwipeSeekRules

    @Test fun plainSwipeWhereNothingPagesHoldThenSlideInAPager() {
        assertEquals(VideoSeekMode.Swipe, rules.mode(canPage = false))
        assertEquals(VideoSeekMode.HoldThenSlide, rules.mode(canPage = true))
    }

    @Test fun theFullWidthIsNinetySecondsOnALongClip() {
        assertEquals(90_000L, rules.deltaMs(1000f, 1000f, durationMs = 600_000))
        assertEquals(-45_000L, rules.deltaMs(-500f, 1000f, durationMs = 600_000))
        assertEquals(12_000L, rules.deltaMs(133.33334f, 1000f, durationMs = 600_000))
    }

    @Test fun aShortClipSpansTheWidthOnce() {
        assertEquals(20_000L, rules.deltaMs(1000f, 1000f, durationMs = 20_000))
        assertEquals(10_000L, rules.deltaMs(500f, 1000f, durationMs = 20_000))
    }

    @Test fun anUnknownLengthUsesNinetySeconds() {
        assertEquals(45_000L, rules.deltaMs(500f, 1000f, durationMs = 0))
    }

    @Test fun noWidthNoSeek() {
        assertEquals(0L, rules.deltaMs(300f, 0f, durationMs = 60_000))
    }

    @Test fun theTargetStaysInsideTheClip() {
        assertEquals(42_000L, rules.target(30_000, 12_000, durationMs = 63_000))
        assertEquals(0L, rules.target(5_000, -20_000, durationMs = 63_000))
        assertEquals(63_000L, rules.target(60_000, 20_000, durationMs = 63_000))
        assertEquals(80_000L, rules.target(60_000, 20_000, durationMs = 0))
    }

    @Test fun thePillShowsTheChangeAndWhereItLands() {
        assertEquals("+0:12 / 1:03", rules.label(51_000, 63_000))
        assertEquals("-0:05 / 0:20", rules.label(25_000, 20_000))
        assertEquals("+0:00 / 0:07", rules.label(7_000, 7_000))
    }

    @Test fun theHoldIsAThirdOfASecond() {
        assertEquals(300L, rules.HOLD_MS)
    }
}
