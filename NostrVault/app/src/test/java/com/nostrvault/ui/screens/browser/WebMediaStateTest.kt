package com.nostrvault.ui.screens.browser

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Audio plan B9 PR 4: reading the driver's answer, and what minimize keeps (iOS: WebAudioRulesTests.swift). */
class WebMediaStateTest {
    // What evaluateJavascript hands back: the script's JSON string, JSON-encoded again.
    private val playing = "\"{\\\"found\\\":true,\\\"playing\\\":true,\\\"hasPlayed\\\":true,\\\"currentTime\\\":12.5," +
        "\\\"duration\\\":1800,\\\"live\\\":false,\\\"kind\\\":\\\"audio\\\",\\\"title\\\":\\\"Episode 12\\\"," +
        "\\\"artist\\\":\\\"The Show\\\",\\\"album\\\":\\\"\\\",\\\"artwork\\\":null,\\\"mediaCount\\\":1,\\\"crossOriginFrames\\\":0}\""

    @Test
    fun readsTheDoubleEncodedAnswer() {
        val state = WebMediaState.fromEvaluateResult(playing)!!
        assertTrue(state.playing)
        assertEquals(12.5, state.currentTime, 0.0)
        assertEquals(1800.0, state.duration!!, 0.0)
        assertEquals("Episode 12", state.title)
        assertEquals("The Show", state.artist)
        assertNull(state.artwork)
        assertTrue(state.canSeek)
    }

    @Test
    fun nothingUsableIsNull() {
        assertNull(WebMediaState.fromEvaluateResult(null))
        assertNull(WebMediaState.fromEvaluateResult("null"))
        assertNull(WebMediaState.fromEvaluateResult("\"not json\""))
    }

    @Test
    fun liveHasNoSeek() {
        val live = WebMediaState(found = true, playing = true, hasPlayed = true, duration = null, live = true)
        assertFalse(live.canSeek)
    }

    @Test
    fun minimizeKeepsOnlyAPageThatPlayed() {
        assertTrue(WebAudioRules.keepsOnMinimize(WebMediaState(found = true, playing = true, hasPlayed = true)))
        assertTrue(WebAudioRules.keepsOnMinimize(WebMediaState(found = true, hasPlayed = true)))
        assertFalse(WebAudioRules.keepsOnMinimize(WebMediaState(found = true)))
        assertFalse(WebAudioRules.keepsOnMinimize(WebMediaState(found = false)))
        assertFalse(WebAudioRules.keepsOnMinimize(null))
    }
}
