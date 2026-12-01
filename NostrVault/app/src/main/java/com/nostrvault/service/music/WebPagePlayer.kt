package com.nostrvault.service.music

import android.net.Uri
import android.os.Looper
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.media3.common.SimpleBasePlayer
import androidx.media3.common.util.UnstableApi
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture

/**
 * A minimized web page as a Media3 player (Audio plan B9 PR 5, RESEARCH/NV_WEB_AUDIO_PILL_2026_11_26.md §3).
 * While a page is the source, [MusicPlaybackService] puts this in its session instead of ExoPlayer, so Media3 keeps
 * the mediaPlayback foreground service alive and draws the notification and lock screen for the page.
 *
 * It owns no audio: it reports what the page last said ([update], from the half-second poll) and hands play, pause,
 * seek, skip and stop to [commands], which drive the page through the page media driver. iOS: the `.web` source in
 * MusicPlayerService.
 */
@UnstableApi
class WebPagePlayer(private val commands: Commands) : SimpleBasePlayer(Looper.getMainLooper()) {
    interface Commands {
        fun play()
        fun pause()
        fun seekTo(seconds: Double)
        fun skip(seconds: Double)
        fun close()
    }

    /** What the pill and the lock screen show. */
    data class Page(
        val title: String,
        val artist: String,
        val artworkUrl: String?,
        val playing: Boolean,
        val positionMs: Long,
        /** Null when unknown or live. */
        val durationMs: Long?,
        val live: Boolean,
    )

    private var page: Page? = null

    /** The page's latest answer. */
    fun update(next: Page) {
        page = next
        invalidateState()
    }

    /** No page: the session goes back to ExoPlayer. */
    fun clear() {
        page = null
        invalidateState()
    }

    override fun getState(): State {
        val p = page ?: return State.Builder()
            .setAvailableCommands(Player.Commands.EMPTY)
            .setPlaybackState(Player.STATE_IDLE)
            .build()
        val commands = Player.Commands.Builder().addAll(
            Player.COMMAND_PLAY_PAUSE, Player.COMMAND_STOP, Player.COMMAND_GET_CURRENT_MEDIA_ITEM,
            Player.COMMAND_GET_METADATA, Player.COMMAND_GET_TIMELINE,
        ).apply {
            if (!p.live && p.durationMs != null) {
                addAll(Player.COMMAND_SEEK_IN_CURRENT_MEDIA_ITEM, Player.COMMAND_SEEK_BACK, Player.COMMAND_SEEK_FORWARD)
            }
        }.build()
        val metadata = MediaMetadata.Builder()
            .setTitle(p.title)
            .setArtist(p.artist)
            .setArtworkUri(p.artworkUrl?.let(Uri::parse))
            .setIsPlayable(true)
            .build()
        val item = MediaItemData.Builder(ID)
            .setMediaItem(MediaItem.Builder().setMediaId(ID).setMediaMetadata(metadata).build())
            .setMediaMetadata(metadata)
            .setIsDynamic(p.live)
            .setIsSeekable(!p.live && p.durationMs != null)
            .apply { p.durationMs?.let { setDurationUs(it * 1000) } }
            .build()
        val position = if (p.playing) PositionSupplier.getExtrapolating(p.positionMs, 1f)
            else PositionSupplier.getConstant(p.positionMs)
        return State.Builder()
            .setAvailableCommands(commands)
            .setPlaylist(listOf(item))
            .setCurrentMediaItemIndex(0)
            .setPlaybackState(Player.STATE_READY)
            .setPlayWhenReady(p.playing, Player.PLAY_WHEN_READY_CHANGE_REASON_USER_REQUEST)
            .setContentPositionMs(position)
            .setSeekBackIncrementMs(SKIP_BACK_MS)
            .setSeekForwardIncrementMs(SKIP_FORWARD_MS)
            .build()
    }

    override fun handleSetPlayWhenReady(playWhenReady: Boolean): ListenableFuture<*> {
        page = page?.copy(playing = playWhenReady)
        if (playWhenReady) commands.play() else commands.pause()
        return Futures.immediateVoidFuture()
    }

    override fun handleSeek(mediaItemIndex: Int, positionMs: Long, seekCommand: Int): ListenableFuture<*> {
        when (seekCommand) {
            Player.COMMAND_SEEK_BACK -> commands.skip(-SKIP_BACK_MS / 1000.0)
            Player.COMMAND_SEEK_FORWARD -> commands.skip(SKIP_FORWARD_MS / 1000.0)
            else -> commands.seekTo(positionMs.coerceAtLeast(0) / 1000.0)
        }
        return Futures.immediateVoidFuture()
    }

    /** The notification's stop: the page closes, as the pill's ✕ does. */
    override fun handleStop(): ListenableFuture<*> {
        commands.close()
        return Futures.immediateVoidFuture()
    }

    companion object {
        const val ID = "web:page"
        const val SKIP_BACK_MS = 15_000L
        const val SKIP_FORWARD_MS = 30_000L
    }
}
