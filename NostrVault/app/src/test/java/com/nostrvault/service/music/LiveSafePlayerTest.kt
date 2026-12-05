package com.nostrvault.service.music

import androidx.media3.common.Player
import io.mockk.every
import io.mockk.mockk
import io.mockk.verify
import org.junit.Test

/** L11: Previous and skip-back from the lock screen never take a live stream into its DVR window. */
class LiveSafePlayerTest {
    private fun player(live: Boolean, hasPrevious: Boolean = false): Player = mockk(relaxed = true) {
        every { isCurrentMediaItemLive } returns live
        every { hasPreviousMediaItem() } returns hasPrevious
    }

    @Test fun `previous on a live stream stays on the broadcast`() {
        val p = player(live = true)
        LiveSafePlayer(p).seekToPrevious()
        verify(exactly = 0) { p.seekToPrevious() }
    }

    @Test fun `skip back on a live stream stays on the broadcast`() {
        val p = player(live = true)
        LiveSafePlayer(p).seekBack()
        verify(exactly = 0) { p.seekBack() }
    }

    @Test fun `songs and episodes keep previous and skip back`() {
        val p = player(live = false)
        LiveSafePlayer(p).seekToPrevious()
        LiveSafePlayer(p).seekBack()
        verify(exactly = 1) { p.seekToPrevious() }
        verify(exactly = 1) { p.seekBack() }
    }

    @Test fun `a live item with an item before it can still go back to it`() {
        val p = player(live = true, hasPrevious = true)
        LiveSafePlayer(p).seekToPrevious()
        verify(exactly = 1) { p.seekToPrevious() }
    }
}
