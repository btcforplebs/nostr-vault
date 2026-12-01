package com.nostrvault.service.audio

import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Audio plan B2: sources, speed steps, skips and where an episode picks up. iOS: AudioPlaybackRulesTests.swift. */
class AudioPlaybackRulesTest {
    @Test
    fun onlyEpisodesAndWebPagesSkipBySeconds() {
        assertTrue(AudioSource.Episode("g").skipsBySeconds)
        assertTrue(AudioSource.Web.skipsBySeconds)
        assertFalse(AudioSource.Wavlake.skipsBySeconds)
        assertFalse(AudioSource.NostrTrack("36787:ab:d").skipsBySeconds)
        assertTrue(AudioSource.Episode("g").allowsSpeed)
        assertFalse(AudioSource.Web.allowsSpeed)
        assertFalse(AudioSource.Wavlake.allowsSpeed)
    }

    @Test
    fun onlyEpisodesRememberTheirPlace() {
        assertTrue(AudioSource.Episode("g").remembersPosition)
        assertFalse(AudioSource.Web.remembersPosition)
        assertFalse(AudioSource.NostrTrack("a").remembersPosition)
    }

    @Test
    fun speedStepsWrapAfterTwo() {
        assertEquals(1.25f, AudioPlaybackRules.nextSpeed(1f))
        assertEquals(2f, AudioPlaybackRules.nextSpeed(1.75f))
        assertEquals(1f, AudioPlaybackRules.nextSpeed(2f))
        assertEquals(1.25f, AudioPlaybackRules.nextSpeed(1.1f))
        assertEquals(1f, AudioPlaybackRules.clampedSpeed(3f))
        assertEquals("1.25×", AudioPlaybackRules.speedLabel(1.25f))
        assertEquals("2×", AudioPlaybackRules.speedLabel(2f))
    }

    @Test
    fun skipStaysInsideTheItem() {
        assertEquals(0L, AudioPlaybackRules.skipTarget(10_000, -15.0, 100_000))
        assertEquals(40_000L, AudioPlaybackRules.skipTarget(10_000, 30.0, 100_000))
        assertEquals(100_000L, AudioPlaybackRules.skipTarget(90_000, 30.0, 100_000))
        assertEquals(120_000L, AudioPlaybackRules.skipTarget(90_000, 30.0, null))
    }

    @Test
    fun resumeKeepsThePlaceInTheMiddleOnly() {
        var p = AudioResumePositions().record("e", 600.0, 3600.0)
        assertEquals(600.0, p.position("e")!!, 0.0)
        p = p.record("e", 10.0, 3600.0)
        assertNull(p.position("e"))
        p = p.record("e", 3580.0, 3600.0)
        assertNull("within 30 s of the end counts as finished", p.position("e"))
        p = p.record("e", 3580.0, 0.0)
        assertEquals("length not known yet: keep it", 3580.0, p.position("e")!!, 0.0)
        assertNull(p.finish("e").position("e"))
    }

    @Test
    fun onlyTheNewestPlacesAreKept() {
        var p = AudioResumePositions()
        for (n in 0..AudioResumePositions.LIMIT) p = p.record("e$n", 100.0, null, nowMs = 1_000_000L + n)
        assertEquals(AudioResumePositions.LIMIT, p.entries.size)
        assertNull(p.position("e0"))
        assertEquals(100.0, p.position("e${AudioResumePositions.LIMIT}")!!, 0.0)
    }

    @Test
    fun placesSurviveARoundTrip() {
        val p = AudioResumePositions().record("e", 600.0, 3600.0, nowMs = 5)
        val text = Json.encodeToString(AudioResumePositions.serializer(), p)
        assertEquals(p, Json.decodeFromString(AudioResumePositions.serializer(), text))
    }
}
