package com.nostrvault.service.music

import androidx.media3.common.ForwardingPlayer
import androidx.media3.common.Player

/**
 * The music session's player, keeping a live stream on the broadcast from the
 * lock screen and notification too (L11). Media3's seekToPrevious on a live
 * item that can seek (a DVR window) and has no item before it seeks to the
 * start of the window (BasePlayer.seekToPrevious → seekToCurrentItem(0)), and
 * seekBack goes 15 s into it; nothing brings it back to live until Play. The
 * app's own buttons already skip both for a live item (MusicPlayer.previous,
 * MusicPlayer.skip); now every controller does. While a voice room is live
 * ([RoomAudioGuard]) Play is refused from every controller too: a song loads
 * paused and never plays over the room.
 */
@androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
internal class LiveSafePlayer(player: Player) : ForwardingPlayer(player) {
    override fun seekToPrevious() {
        if (isCurrentMediaItemLive && !hasPreviousMediaItem()) return
        super.seekToPrevious()
    }

    override fun play() {
        if (RoomAudioGuard.callIsActive) { RoomAudioGuard.refused(); return }
        super.play()
    }

    override fun setPlayWhenReady(playWhenReady: Boolean) {
        if (playWhenReady && RoomAudioGuard.callIsActive) { RoomAudioGuard.refused(); return }
        super.setPlayWhenReady(playWhenReady)
    }

    override fun seekBack() {
        if (isCurrentMediaItemLive) return
        super.seekBack()
    }
}
