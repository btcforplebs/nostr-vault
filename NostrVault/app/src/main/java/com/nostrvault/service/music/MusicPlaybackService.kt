package com.nostrvault.service.music

import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService

/**
 * Plays Wavlake songs (and minimized live-stream and video-clip sound) app-wide. As a
 * Media3 MediaSessionService it runs as a mediaPlayback foreground service
 * while playing, so music keeps going with the screen off or the app in the
 * background, and Media3 draws the notification and lock-screen controls.
 * iOS: MusicPlayerService.swift.
 */
@androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
class MusicPlaybackService : MediaSessionService() {
    private var session: MediaSession? = null
    private var exo: ExoPlayer? = null
    /** [exo] as the session sees it: no lock-screen seek into a live stream's past (L11). */
    private var exoForSession: Player? = null
    /** The minimized web page's player while a page is the source (Audio plan B9). */
    private var web: WebPagePlayer? = null
    /** The stream window's own player, carried on in the mini player ([adoptLive]). */
    private var adopted: ExoPlayer? = null

    override fun onCreate() {
        super.onCreate()
        val player = ExoPlayer.Builder(this)
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(C.USAGE_MEDIA)
                    .setContentType(C.AUDIO_CONTENT_TYPE_MUSIC)
                    .build(),
                /* handleAudioFocus = */ true,
            )
            // Pause when headphones are unplugged.
            .setHandleAudioBecomingNoisy(true)
            // Keep the CPU and Wi-Fi awake while streaming with the screen off.
            .setWakeMode(C.WAKE_MODE_NETWORK)
            // Episodes skip back 15 s and forward 30 s, from the app, the
            // notification or the lock screen alike (Audio plan B2).
            .setSeekBackIncrementMs(15_000)
            .setSeekForwardIncrementMs(30_000)
            // A minimized video clip plays from the viewers' cache.
            .setMediaSourceFactory(MusicMediaSources(this))
            .build()
        // A live stream rejoins the broadcast on Play, from the app, the
        // notification or the lock screen alike, and an item that fell behind
        // the live window is reloaded at the live edge.
        player.addListener(LiveRejoinListener(player))
        exo = player
        val forSession = LiveSafePlayer(player)
        exoForSession = forSession
        session = MediaSession.Builder(this, forSession).build()
        instance = this
    }

    /**
     * A minimized web page plays: the session's player becomes a [WebPagePlayer] reporting [page], so Media3 keeps
     * the foreground service, notification and lock screen for it. ExoPlayer stops first: one thing at a time.
     */
    fun showWebPage(page: WebPagePlayer.Page, commands: WebPagePlayer.Commands) {
        val s = session ?: return
        val pagePlayer = web ?: WebPagePlayer(commands).also { web = it }
        if (s.player !== pagePlayer) {
            endAdopted()
            exo?.run { stop(); clearMediaItems() }
            s.player = pagePlayer
        }
        pagePlayer.update(page)
    }

    /** The page went back to the browser or closed: ExoPlayer has the session again. */
    fun endWebPage() {
        val s = session ?: return
        web?.clear()
        exoForSession?.let { if (s.player !== it) s.player = it }
    }

    /**
     * A live stream minimized from its window: the window's own player becomes the session's, as it is,
     * so the sound never stops and the broadcast never jumps (a second player started cold: ~1-2 s of
     * silence and a different place in the stream). [item] only gives it the mini player's id and the
     * notification's title and art: same link, so the stream is not loaded again. ExoPlayer stops first.
     */
    fun adoptLive(player: ExoPlayer, item: androidx.media3.common.MediaItem) {
        val s = session ?: return
        if (adopted !== player) endAdopted()
        exo?.run { stop(); clearMediaItems() }
        // Screen off with the stream in the background: keep the CPU and Wi-Fi up, as for ExoPlayer.
        player.setWakeMode(C.WAKE_MODE_NETWORK)
        if (player.mediaItemCount > 0) player.replaceMediaItem(player.currentMediaItemIndex, item)
        else player.setMediaItem(item)
        adopted = player
        s.player = LiveSafePlayer(player)
    }

    /** The adopted stream ends (✕, another item, a failure): it is let go and ExoPlayer has the session again. */
    fun endAdopted() {
        val p = adopted ?: return
        adopted = null
        val s = session
        exoForSession?.let { if (s != null && s.player !== it) s.player = it }
        p.release()
    }

    /** Whether [player] is the session's adopted live player. */
    fun owns(player: Player): Boolean = adopted === player

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession? = session

    /**
     * Swiping the app away while paused, or on an item that ended or failed, stops the service;
     * while playing or buffering, music carries on (L12).
     */
    override fun onTaskRemoved(rootIntent: android.content.Intent?) {
        val player = session?.player
        if (player == null ||
            !MiniPlayerEnd.keepServiceOnTaskRemoved(player.playWhenReady, player.playbackState, player.mediaItemCount)
        ) stopSelf()
    }

    override fun onDestroy() {
        if (instance === this) instance = null
        session?.release()
        exo?.release()
        web?.release()
        adopted?.release()
        adopted = null
        exo = null
        exoForSession = null
        web = null
        session = null
        super.onDestroy()
    }

    companion object {
        /** The running service (main thread), for the web page swap. */
        var instance: MusicPlaybackService? = null
            private set
    }
}
