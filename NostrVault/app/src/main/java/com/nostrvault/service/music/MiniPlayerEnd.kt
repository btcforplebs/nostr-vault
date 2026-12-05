package com.nostrvault.service.music

import androidx.media3.common.PlaybackException
import androidx.media3.common.Player

/**
 * When the mini player lets go of what it holds, and when swiping the app
 * away stops the music service (L12).
 */
object MiniPlayerEnd {
    /**
     * A clip or live stream plays once: when it ends, or fails, it leaves the mini player. Falling behind the
     * live window is not a failure here: [LiveRejoinListener] reloads it at the edge. Songs stay for the queue.
     */
    fun shouldClear(isVideo: Boolean, isLive: Boolean, state: Int, errorCode: Int?): Boolean {
        if (!isVideo && !isLive) return false
        if (state == Player.STATE_ENDED) return true
        return state == Player.STATE_IDLE && errorCode != null &&
            errorCode != PlaybackException.ERROR_CODE_BEHIND_LIVE_WINDOW
    }

    /**
     * Swiping the app away keeps the service only while something plays or is loading: play pressed on an item
     * that ended or failed (idle) would otherwise keep the foreground service and notification for ever.
     */
    fun keepServiceOnTaskRemoved(playWhenReady: Boolean, state: Int, itemCount: Int): Boolean =
        playWhenReady && itemCount > 0 && (state == Player.STATE_READY || state == Player.STATE_BUFFERING)
}
