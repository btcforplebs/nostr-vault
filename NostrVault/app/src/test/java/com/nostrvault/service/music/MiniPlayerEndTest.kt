package com.nostrvault.service.music

import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MiniPlayerEndTest {
    private val io = PlaybackException.ERROR_CODE_IO_BAD_HTTP_STATUS
    private val behind = PlaybackException.ERROR_CODE_BEHIND_LIVE_WINDOW

    @Test fun `an ended video clip leaves the mini player`() {
        assertTrue(MiniPlayerEnd.shouldClear(isVideo = true, isLive = false, state = Player.STATE_ENDED, errorCode = null))
    }

    @Test fun `an ended live stream leaves the mini player`() {
        assertTrue(MiniPlayerEnd.shouldClear(isVideo = false, isLive = true, state = Player.STATE_ENDED, errorCode = null))
    }

    @Test fun `a failed live stream leaves the mini player`() {
        assertTrue(MiniPlayerEnd.shouldClear(isVideo = false, isLive = true, state = Player.STATE_IDLE, errorCode = io))
    }

    @Test fun `a failed video clip leaves the mini player`() {
        assertTrue(MiniPlayerEnd.shouldClear(isVideo = true, isLive = false, state = Player.STATE_IDLE, errorCode = io))
    }

    @Test fun `falling behind the live window is left to the rejoin listener`() {
        assertFalse(MiniPlayerEnd.shouldClear(isVideo = false, isLive = true, state = Player.STATE_IDLE, errorCode = behind))
    }

    @Test fun `a song that ends or fails stays for the queue`() {
        assertFalse(MiniPlayerEnd.shouldClear(isVideo = false, isLive = false, state = Player.STATE_ENDED, errorCode = null))
        assertFalse(MiniPlayerEnd.shouldClear(isVideo = false, isLive = false, state = Player.STATE_IDLE, errorCode = io))
    }

    @Test fun `a live stream that is playing or buffering stays`() {
        assertFalse(MiniPlayerEnd.shouldClear(isVideo = false, isLive = true, state = Player.STATE_READY, errorCode = null))
        assertFalse(MiniPlayerEnd.shouldClear(isVideo = false, isLive = true, state = Player.STATE_BUFFERING, errorCode = null))
    }

    @Test fun `swipe away keeps the service while playing or buffering`() {
        assertTrue(MiniPlayerEnd.keepServiceOnTaskRemoved(true, Player.STATE_READY, 1))
        assertTrue(MiniPlayerEnd.keepServiceOnTaskRemoved(true, Player.STATE_BUFFERING, 1))
    }

    @Test fun `swipe away stops the service when paused or empty`() {
        assertFalse(MiniPlayerEnd.keepServiceOnTaskRemoved(false, Player.STATE_READY, 1))
        assertFalse(MiniPlayerEnd.keepServiceOnTaskRemoved(true, Player.STATE_READY, 0))
    }

    @Test fun `swipe away stops the service on an ended or failed item left on play`() {
        assertFalse(MiniPlayerEnd.keepServiceOnTaskRemoved(true, Player.STATE_ENDED, 1))
        assertFalse(MiniPlayerEnd.keepServiceOnTaskRemoved(true, Player.STATE_IDLE, 1))
    }
}
