package com.nostrvault.service.music

import androidx.media3.common.Player

/**
 * A stream window's own player while the window is off screen. Off screen it
 * stops: paused, the live player still filled its buffer and reloaded the
 * playlist (about 41 MB in two minutes with the screen off, perf review
 * 2026-12-02 #4). Back on screen it rejoins the broadcast where it is now,
 * playing again if it was playing, or if another app had taken the sound.
 */
class LiveOffScreen(private val player: Player) : Player.Listener {
    private var pausedByOtherApp = false
    private var stoppedOffScreen = false
    private var wasPlaying = false

    override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
        pausedByOtherApp = !playWhenReady &&
            reason == Player.PLAY_WHEN_READY_CHANGE_REASON_AUDIO_FOCUS_LOSS
    }

    /** ON_STOP. */
    fun onStop() {
        if (stoppedOffScreen) return
        wasPlaying = player.playWhenReady
        stoppedOffScreen = true
        player.stop()
    }

    /** ON_START. */
    fun onStart() {
        if (!stoppedOffScreen && !pausedByOtherApp) return
        val play = (stoppedOffScreen && wasPlaying) || pausedByOtherApp
        stoppedOffScreen = false
        pausedByOtherApp = false
        wasPlaying = false
        player.rejoinLiveEdge()
        if (play) player.play()
    }
}
