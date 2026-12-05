package com.nostrvault.service.music

import androidx.media3.common.Player
import io.mockk.every
import io.mockk.mockk
import io.mockk.verify
import org.junit.Test

class LiveOffScreenTest {

    private fun player(playing: Boolean, state: Int = Player.STATE_IDLE): Player = mockk(relaxed = true) {
        every { playWhenReady } returns playing
        every { playbackState } returns state
    }

    @Test fun `off screen the player stops, not pauses`() {
        val p = player(playing = true, state = Player.STATE_READY)
        LiveOffScreen(p).onStop()
        verify { p.stop() }
        verify(exactly = 0) { p.pause() }
    }

    @Test fun `a paused stream stops off screen too`() {
        val p = player(playing = false, state = Player.STATE_READY)
        LiveOffScreen(p).onStop()
        verify { p.stop() }
    }

    @Test fun `back on screen a playing stream reloads at the live edge and plays`() {
        val p = player(playing = true)
        val o = LiveOffScreen(p)
        o.onStop()
        o.onStart()
        verify { p.seekToDefaultPosition() }
        verify { p.prepare() }
        verify { p.play() }
    }

    @Test fun `back on screen a paused stream reloads but stays paused`() {
        val p = player(playing = false)
        val o = LiveOffScreen(p)
        o.onStop()
        o.onStart()
        verify { p.prepare() }
        verify(exactly = 0) { p.play() }
    }

    @Test fun `another app's sound is given back on return`() {
        val p = player(playing = false, state = Player.STATE_READY)
        val o = LiveOffScreen(p)
        o.onPlayWhenReadyChanged(false, Player.PLAY_WHEN_READY_CHANGE_REASON_AUDIO_FOCUS_LOSS)
        o.onStart()
        verify { p.play() }
    }

    @Test fun `a start with nothing stopped does nothing`() {
        val p = player(playing = true, state = Player.STATE_READY)
        LiveOffScreen(p).onStart()
        verify(exactly = 0) { p.play() }
        verify(exactly = 0) { p.seekToDefaultPosition() }
    }

    // L13 (Logen 2026-12-04): back in the app while Spotify plays, the stream stays paused.
    @Test fun `back on screen over another app's sound a playing stream stays paused`() {
        val p = player(playing = true)
        val o = LiveOffScreen(p, otherAudioPlaying = { true })
        o.onStop()
        o.onStart()
        verify { p.prepare() }
        verify(exactly = 0) { p.play() }
    }

    @Test fun `another app's sound still playing is not taken back on return`() {
        val p = player(playing = false, state = Player.STATE_READY)
        val o = LiveOffScreen(p, otherAudioPlaying = { true })
        o.onPlayWhenReadyChanged(false, Player.PLAY_WHEN_READY_CHANGE_REASON_AUDIO_FOCUS_LOSS)
        o.onStart()
        verify(exactly = 0) { p.play() }
    }

    @Test fun `the minimized stream's foreground rule waits for other sound to stop`() {
        org.junit.Assert.assertFalse(LiveForegroundResume.shouldPlay(wanted = true, otherAudioPlaying = true))
        org.junit.Assert.assertTrue(LiveForegroundResume.shouldPlay(wanted = true, otherAudioPlaying = false))
        org.junit.Assert.assertFalse(LiveForegroundResume.shouldPlay(wanted = false, otherAudioPlaying = false))
    }
}
