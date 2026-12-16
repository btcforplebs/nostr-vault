package com.nostrvault.service.music

import android.content.ComponentName
import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import com.google.common.util.concurrent.MoreExecutors
import com.nostrvault.data.model.LiveStream
import com.nostrvault.data.music.WavlakeTrack
import com.nostrvault.ui.components.setSoundOnly
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * Something the app-wide player can play: a Wavlake song, a live stream's
 * sound, or a minimized video clip's sound. iOS: PlayerTrack in MusicPlayerService.swift.
 */
data class PlayerTrack(
    val id: String,
    val title: String,
    val artist: String,
    val artworkUrl: String?,
    val audioUrl: String,
    val durationSec: Int?,
    val isLive: Boolean = false,
    val albumTitle: String? = null,
    val pageUrl: String? = null,
    /** The song behind this item, for Share and the artist's profile. */
    val wavlake: WavlakeTrack? = null,
    /** A live stream's host, or a minimized clip's author, for opening their profile. */
    val hostPubkey: String? = null,
    /** A video clip minimized from a full-screen viewer: plays once, sound only, from the video cache. */
    val isVideo: Boolean = false,
    /** A minimized web page (Audio plan B9): driven through the page, reopened in the browser. */
    val isWeb: Boolean = false,
    /** Where it comes from (Audio plan B2); null for live and clips. */
    val source: com.nostrvault.service.audio.AudioSource? = null,
    /** Its speed, used where the source allows one (episodes). */
    val rate: Float = 1f,
    /** Where to start, ahead of any remembered place (AudioResumeStore), in ms. */
    val resumeAtMs: Long? = null,
    /** An episode's show, so the player can zap its podcaster ([com.nostrvault.data.podcast.PlayerPodcast]). */
    val podcast: com.nostrvault.data.podcast.PlayerPodcast? = null,
) {
    /** Back 15 / forward 30 instead of previous / next. */
    val skipsBySeconds: Boolean get() = source?.skipsBySeconds == true
    val allowsSpeed: Boolean get() = source?.allowsSpeed == true

    companion object {
        private const val VIDEO_ID_PREFIX = "video:"

        fun videoId(uri: String) = VIDEO_ID_PREFIX + uri
        fun isVideoId(id: String) = id.startsWith(VIDEO_ID_PREFIX)

        fun of(t: WavlakeTrack) = PlayerTrack(
            id = t.id, title = t.title, artist = t.artist, artworkUrl = t.albumArtUrl,
            audioUrl = t.mediaUrl, durationSec = t.duration, albumTitle = t.albumTitle,
            pageUrl = t.pageUrl, wavlake = t, source = com.nostrvault.service.audio.AudioSource.Wavlake,
        )
    }
}

/**
 * The app's handle on [MusicPlaybackService]: queues tracks, and publishes
 * what's playing for the music screen and the mini player. Talks to the
 * service through a Media3 MediaController, so the notification, the lock
 * screen, headphones and the app all drive the same player.
 */
object MusicPlayer {
    private var controller: MediaController? = null
    private var appContext: Context? = null
    private val main = Handler(Looper.getMainLooper())
    private var pending: (() -> Unit)? = null
    private var connecting = false

    /** The queue as the UI knows it; index-aligned with the player's items. */
    private var queue: List<PlayerTrack> = emptyList()

    private val _current = MutableStateFlow<PlayerTrack?>(null)
    val current: StateFlow<PlayerTrack?> = _current.asStateFlow()
    private val _isPlaying = MutableStateFlow(false)
    val isPlaying: StateFlow<Boolean> = _isPlaying.asStateFlow()
    private val _isBuffering = MutableStateFlow(false)
    val isBuffering: StateFlow<Boolean> = _isBuffering.asStateFlow()
    private val _positionMs = MutableStateFlow(0L)
    val positionMs: StateFlow<Long> = _positionMs.asStateFlow()
    private val _durationMs = MutableStateFlow(0L)
    val durationMs: StateFlow<Long> = _durationMs.asStateFlow()
    /** The current item's speed: 1 unless its source allows one. */
    /** Streaming sats ([PlaybackObserver]); set once by the service. */
    @Volatile var observer: PlaybackObserver? = null

    private fun report(c: MediaController) {
        val t = _current.value?.takeIf { !it.isLive && !it.isVideo && !it.isWeb } ?: return
        observer?.observe(t, c.currentPosition.coerceAtLeast(0) / 1000.0, c.playbackParameters.speed.toDouble(), c.isPlaying)
    }

    private val _rate = MutableStateFlow(1f)
    val rate: StateFlow<Float> = _rate.asStateFlow()
    private val _hasNext = MutableStateFlow(false)
    val hasNext: StateFlow<Boolean> = _hasNext.asStateFlow()

    /** The queue is in shuffled order; turning it off puts back the order it was played in. */
    private val _isShuffled = MutableStateFlow(false)
    val isShuffled: StateFlow<Boolean> = _isShuffled.asStateFlow()
    /** The queue's order before shuffle, while shuffle is on. */
    private var unshuffledQueue: List<PlayerTrack> = emptyList()

    /** The queue in play order, and where the player is in it, for Up Next. */
    private val _queueState = MutableStateFlow<List<PlayerTrack>>(emptyList())
    val queueState: StateFlow<List<PlayerTrack>> = _queueState.asStateFlow()
    private val _index = MutableStateFlow(0)
    val index: StateFlow<Int> = _index.asStateFlow()

    /** Kept across queues; a live stream ignores it. */
    private val _repeatMode = MutableStateFlow(MusicRepeatMode.OFF)
    val repeatMode: StateFlow<MusicRepeatMode> = _repeatMode.asStateFlow()
    /** The stream whose sound is playing, so the full player can offer Watch. */
    private val _liveStream = MutableStateFlow<LiveStream?>(null)
    val liveStream: StateFlow<LiveStream?> = _liveStream.asStateFlow()

    /**
     * The player behind the live stream at [address], while that is what the
     * mini player has minimized; null otherwise. The stream window shows its
     * video rather than opening the stream a second time, so popping out and
     * back in never stops the sound. iOS: MusicPlayerService.livePlayer.
     */
    fun livePlayer(address: String): Player? {
        val c = controller ?: return null
        if (_current.value?.isLive != true || _liveStream.value?.address != address) return null
        return c
    }

    /**
     * The player behind the minimized video clip, while one is what the mini
     * player is playing; null otherwise. The clip's viewer (SharedVideoPlayer)
     * shows this player's picture, so opening the clip again carries on at the
     * bar's time with no second copy.
     */
    fun videoPlayer(): Player? {
        val c = controller ?: return null
        if (_current.value?.isVideo != true) return null
        return c
    }

    fun init(context: Context) {
        appContext = context.applicationContext
        WebPageSource.install()
        OtherAppAudio.install(context)
        RoomAudioGuard.install(context)
        com.nostrvault.service.audio.AudioResumeStore.init(context)
    }

    // MARK: a minimized web page (Audio plan B9)

    /** A page that plays was minimized: it becomes the one item. [swap] puts its player in the session. */
    internal fun startWeb(track: PlayerTrack, swap: () -> Unit) {
        dropHanded()
        _liveStream.value = null
        queue = listOf(track)
        _isShuffled.value = false
        unshuffledQueue = emptyList()
        _current.value = track
        withController { swap(); sync() }
    }

    /** The page's latest title, art and length. */
    internal fun updateWeb(track: PlayerTrack) {
        if (_current.value?.isWeb != true) return
        if (queue.firstOrNull() != track) {
            queue = listOf(track)
            _current.value = track
        }
    }

    /** The page went back to the browser or closed. */
    internal fun clearWeb() {
        if (_current.value?.isWeb != true && queue.firstOrNull()?.isWeb != true) return
        queue = emptyList()
        _current.value = null
        _isPlaying.value = false
        main.removeCallbacks(ticker)
    }

    /** One thing at a time: anything else that plays closes a minimized page first. */
    private fun closeWebPage() {
        if (_current.value?.isWeb == true) com.nostrvault.ui.screens.browser.WebAudioSession.close()
    }



    /** Connects to the service on first use, then runs [action]. */
    private fun withController(action: (MediaController) -> Unit) {
        controller?.let { action(it); return }
        pending = { controller?.let(action) }
        if (connecting) return
        val ctx = appContext ?: return
        connecting = true
        val token = SessionToken(ctx, ComponentName(ctx, MusicPlaybackService::class.java))
        val future = MediaController.Builder(ctx, token).buildAsync()
        future.addListener({
            connecting = false
            val c = runCatching { future.get() }.getOrNull() ?: return@addListener
            controller = c
            c.addListener(listener)
            sync()
            pending?.invoke()
            pending = null
        }, MoreExecutors.directExecutor())
    }

    private val listener = object : Player.Listener {
        override fun onEvents(player: Player, events: Player.Events) {
            // A minimized clip or live stream plays once: when it ends or fails
            // the mini player goes, rather than sitting on a dead item (L12).
            val t = queue.getOrNull(player.currentMediaItemIndex)
            if ((events.contains(Player.EVENT_PLAYBACK_STATE_CHANGED) || events.contains(Player.EVENT_PLAYER_ERROR)) &&
                MiniPlayerEnd.shouldClear(
                    isVideo = t?.isVideo == true,
                    isLive = t?.isLive == true,
                    state = player.playbackState,
                    errorCode = player.playerError?.errorCode,
                )
            ) {
                stop()
                return
            }
            sync()
        }

        /** A new item: its own speed, and an episode picks up where it was left (Audio plan B2). */
        override fun onMediaItemTransition(mediaItem: MediaItem?, reason: Int) {
            val c = controller ?: return
            if (reason == Player.MEDIA_ITEM_TRANSITION_REASON_AUTO) lastItem?.let { finishResume(it); observer?.ended(it) }
            val t = queue.getOrNull(c.currentMediaItemIndex)
            lastItem = t
            applyItemSettings(c, t)
            val start = t?.let { com.nostrvault.service.audio.AudioResumeStore.startMs(it.id, it.source, it.resumeAtMs) }
            if (start != null && c.currentPosition < 1000) c.seekTo(start)
        }

        override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
            pausedByInterruption = !playWhenReady &&
                reason == Player.PLAY_WHEN_READY_CHANGE_REASON_AUDIO_FOCUS_LOSS &&
                !appInForeground &&
                _current.value?.isLive == true
        }
    }

    /**
     * Set when another app took the sound from a playing live stream while
     * this app was in the background, so coming back carries on with it
     * ([setAppInForeground]) once that app's sound has stopped. The app's own videos take the sound only while
     * it is in front, and the mini player stays paused for those, as it does
     * for songs and for anything the owner paused.
     */
    private var pausedByInterruption = false
    private var appInForeground = false

    /** Called from MainActivity's onStart/onStop. */
    fun setAppInForeground(foreground: Boolean) {
        appInForeground = foreground
        if (!foreground) observer?.leftForeground()
        // Back in front, the position moves again at its on-screen pace.
        if (foreground) sync()
        if (!foreground || !pausedByInterruption) return
        pausedByInterruption = false
        val c = controller ?: return
        if (_current.value?.isLive != true || c.playWhenReady) return
        // Spotify (or any other app) still playing: the stream stays paused (L13).
        if (!LiveForegroundResume.shouldPlay(wanted = true, otherAudioPlaying = OtherAppAudio.isPlaying())) return
        if (c.playbackState == Player.STATE_IDLE) c.prepare()
        c.play()
    }

    /** The item that last became current, so the end of an episode forgets its place. */
    private var lastItem: PlayerTrack? = null

    private fun applyItemSettings(c: MediaController, t: PlayerTrack?) {
        val r = if (t?.allowsSpeed == true) com.nostrvault.service.audio.AudioPlaybackRules.clampedSpeed(t.rate) else 1f
        _rate.value = r
        if (c.playbackParameters.speed != r) c.setPlaybackSpeed(r)
    }

    private fun finishResume(t: PlayerTrack) = com.nostrvault.service.audio.AudioResumeStore.finish(t.id, t.source)

    /** Keeps the current episode's place. */
    private fun noteResume(flush: Boolean = false) {
        val c = controller ?: return
        val t = _current.value ?: return
        com.nostrvault.service.audio.AudioResumeStore.note(t.id, t.source, c.currentPosition, c.duration, flush)
    }

    private val ticker = object : Runnable {
        override fun run() {
            val c = controller ?: return
            _positionMs.value = c.currentPosition.coerceAtLeast(0)
            val d = c.duration
            if (d > 0) _durationMs.value = d
            if (c.isPlaying) noteResume()
            report(c)
            if (c.isPlaying) tickDelayMs()?.let { main.postDelayed(this, it) }
        }
    }

    /** The position tick for what is playing now, or null for none (MusicTick). */
    private fun tickDelayMs(): Long? = MusicTick.delayMs(_current.value?.isLive == true, appInForeground)

    private fun sync() {
        val c = controller ?: return
        val idx = c.currentMediaItemIndex
        _current.value = if (c.mediaItemCount > 0) queue.getOrNull(idx) else null
        _queueState.value = queue
        _index.value = idx
        _isPlaying.value = c.isPlaying
        _isBuffering.value = c.playbackState == Player.STATE_BUFFERING
        _hasNext.value = c.hasNextMediaItem() && queue.getOrNull(idx)?.let { it.isLive || it.isVideo } != true
        _positionMs.value = c.currentPosition.coerceAtLeast(0)
        _durationMs.value = c.duration.takeIf { it > 0 }
            ?: ((queue.getOrNull(idx)?.durationSec ?: 0) * 1000L)
        report(c)
        if (c.playbackState == Player.STATE_ENDED) _current.value?.let { t -> observer?.ended(t) }
        main.removeCallbacks(ticker)
        if (c.isPlaying && tickDelayMs() != null) main.post(ticker)
    }

    private fun item(t: PlayerTrack): MediaItem = MediaItem.Builder()
        .setMediaId(t.id)
        .setUri(t.audioUrl)
        .setMediaMetadata(
            MediaMetadata.Builder()
                .setTitle(t.title)
                .setArtist(t.artist)
                .setAlbumTitle(t.albumTitle)
                .setArtworkUri(t.artworkUrl?.let(Uri::parse))
                .setIsPlayable(true)
                .build(),
        )
        .build()

    /** Plays Wavlake [tracks] from [startIndex]; the rest queue up after it. */
    fun play(tracks: List<WavlakeTrack>, startIndex: Int = 0) =
        playTracks(tracks.map(PlayerTrack::of), startIndex)

    /**
     * Listens to a live stream: sound only, in the mini player and the
     * notification. Replaces whatever was queued. iOS: playLive(stream:item:).
     */
    fun playLive(stream: LiveStream, track: PlayerTrack) {
        playTracks(listOf(track), 0)
        _liveStream.value = stream
    }

    /**
     * The stream window's own [player] handed over on minimize, between the screen and the service.
     * The screen must not release it once it is here ([holds]).
     */
    private var handed: androidx.media3.exoplayer.ExoPlayer? = null

    /** Whether [player] went to the mini player, so its screen leaves it playing. */
    fun holds(player: Player): Boolean = handed === player

    /**
     * Minimizes a live stream with the window's own [player]: it carries on in the mini player as the
     * same player, sound only, with no gap and no jump in the broadcast (a fresh player took 1-2 s and
     * joined at a different place). Replaces whatever was queued. iOS: MusicPlayerService.adoptLive.
     */
    fun adoptLive(stream: LiveStream, track: PlayerTrack, player: androidx.media3.exoplayer.ExoPlayer) {
        closeWebPage()
        dropHanded()
        handed = player
        queue = listOf(track)
        _isShuffled.value = false
        unshuffledQueue = emptyList()
        _current.value = track
        lastItem = track
        player.setSoundOnly(true)
        if (!player.playWhenReady) {
            if (player.playbackState == Player.STATE_IDLE) player.prepare()
            player.play()
        }
        withController { c ->
            // Something else started while the service was connecting: this one is already let go.
            if (handed !== player) return@withController
            val service = MusicPlaybackService.instance
            if (service == null) {
                handed = null
                player.release()
                playLive(stream, track)
                return@withController
            }
            service.adoptLive(player, item(track))
            _liveStream.value = stream
            applyRepeat(c)
            sync()
        }
    }

    /** Lets go of a handed-over stream player: something else plays now, or the mini player closed. */
    private fun dropHanded() {
        val p = handed ?: return
        handed = null
        val service = MusicPlaybackService.instance
        if (service != null && service.owns(p)) service.endAdopted() else p.release()
    }

    /**
     * Carries a full-screen video on in the mini player from [positionMs]:
     * sound only (the video track is off, as for a minimized live stream),
     * played once, from the same cache the viewer filled. Replaces whatever
     * was queued. The viewer must have paused its own player first, so the
     * sound never plays twice. iOS: MusicPlayerService.playVideo.
     */
    fun playVideo(track: PlayerTrack, positionMs: Long) {
        closeWebPage()
        dropHanded()
        _liveStream.value = null
        queue = listOf(track)
        _isShuffled.value = false
        unshuffledQueue = emptyList()
        _current.value = track
        withController { c ->
            c.setSoundOnly(true)
            c.setMediaItems(listOf(item(track)), 0, positionMs.coerceAtLeast(0))
            applyRepeat(c)
            c.prepare()
            c.play()
        }
    }

    fun playTracks(tracks: List<PlayerTrack>, startIndex: Int = 0) {
        if (tracks.isEmpty()) return
        closeWebPage()
        dropHanded()
        _liveStream.value = null
        queue = tracks
        _isShuffled.value = false
        unshuffledQueue = emptyList()
        _current.value = tracks.getOrNull(startIndex)
        val first = tracks.getOrNull(startIndex)
        lastItem = first
        val startMs = first?.let { com.nostrvault.service.audio.AudioResumeStore.startMs(it.id, it.source, it.resumeAtMs) } ?: 0L
        withController { c ->
            // A live stream in the mini player is heard, not seen: sound only
            // from the start, not only once the bar is drawn (a stream left
            // for the composer, with no bar, downloaded full video all night).
            // The stream window turns the picture back on when it takes it.
            if (first?.isLive == true) c.setSoundOnly(true)
            c.setMediaItems(tracks.map(::item), startIndex.coerceIn(0, tracks.lastIndex), startMs)
            applyItemSettings(c, first)
            applyRepeat(c)
            c.prepare()
            c.play()
        }
    }

    /**
     * Plays [tracks] in a random order, with shuffle showing as on, so
     * turning it off goes back to the list's own order.
     */
    fun playShuffled(tracks: List<WavlakeTrack>) {
        if (tracks.isEmpty()) return
        val ordered = tracks.map(PlayerTrack::of)
        playTracks(ordered.shuffled(), 0)
        unshuffledQueue = ordered
        _isShuffled.value = true
    }

    /**
     * Shuffles everything but the song playing, which keeps playing at the
     * top; off, the original order comes back with the current song in
     * place. The playing item is never touched, so the song doesn't skip.
     */
    fun toggleShuffle() = withController { c ->
        val idx = c.currentMediaItemIndex
        val playing = queue.getOrNull(idx) ?: return@withController
        if (playing.isLive || c.mediaItemCount != queue.size) return@withController
        val (newQueue, newIndex) = if (_isShuffled.value) {
            MusicQueueOrder.unshuffle(unshuffledQueue, queue, playing.id) { it.id }
                .also { unshuffledQueue = emptyList() }
        } else {
            unshuffledQueue = queue
            MusicQueueOrder.shuffleAround(queue, idx) to 0
        }
        queue = newQueue
        _isShuffled.value = !_isShuffled.value
        // Everything around the playing item goes, then the new order is
        // put back before and after it.
        if (idx + 1 < c.mediaItemCount) c.removeMediaItems(idx + 1, c.mediaItemCount)
        if (idx > 0) c.removeMediaItems(0, idx)
        val before = newQueue.subList(0, newIndex)
        val after = newQueue.subList(newIndex + 1, newQueue.size)
        if (after.isNotEmpty()) c.addMediaItems(after.map(::item))
        if (before.isNotEmpty()) c.addMediaItems(0, before.map(::item))
        sync()
    }

    /** Plays the queue's song at [position], from Up Next. */
    fun jump(position: Int) = withController { c ->
        if (position !in 0 until c.mediaItemCount || position == c.currentMediaItemIndex) return@withController
        c.seekToDefaultPosition(position)
        if (c.playbackState == Player.STATE_IDLE) c.prepare()
        c.play()
    }

    /** Off → repeat all → repeat one → off. */
    fun cycleRepeat() {
        _repeatMode.value = _repeatMode.value.next()
        withController { c -> applyRepeat(c); sync() }
    }

    /**
     * The owner's repeat choice, except on a live stream, which has no end to
     * go round from, and on a minimized clip, which plays once (a looping clip
     * would play on for ever with the screen off).
     */
    private fun applyRepeat(c: MediaController) {
        val once = queue.getOrNull(c.currentMediaItemIndex)?.let { it.isLive || it.isVideo } == true
        c.repeatMode = if (once) Player.REPEAT_MODE_OFF else when (_repeatMode.value) {
            MusicRepeatMode.OFF -> Player.REPEAT_MODE_OFF
            MusicRepeatMode.ALL -> Player.REPEAT_MODE_ALL
            MusicRepeatMode.ONE -> Player.REPEAT_MODE_ONE
        }
    }

    fun togglePlayPause() = withController { c ->
        if (c.isPlaying) {
            noteResume(flush = true)
            c.pause()
        } else {
            // A failed item is loaded again; a live one then rejoins the
            // broadcast where it is now (LiveRejoinListener in the service).
            if (c.playbackState == Player.STATE_IDLE) c.prepare()
            c.play()
        }
    }
    fun pause() = withController { noteResume(flush = true); it.pause() }

    /** 1x → 1.25x → 1.5x → 1.75x → 2x → 1x, for episodes. */
    fun cycleSpeed() = withController { c ->
        val idx = c.currentMediaItemIndex
        val t = queue.getOrNull(idx)?.takeIf { it.allowsSpeed } ?: return@withController
        val next = com.nostrvault.service.audio.AudioPlaybackRules.nextSpeed(_rate.value)
        queue = queue.toMutableList().also { it[idx] = t.copy(rate = next) }
        _current.value = queue[idx]
        applyItemSettings(c, queue[idx])
    }

    /** Back or forward [seconds] within the item, never past either end (a web page through the page). */
    fun skipBy(seconds: Double) {
        val t = _current.value ?: return
        if (t.isLive) return
        if (t.isWeb) { com.nostrvault.ui.screens.browser.WebAudioSession.skip(seconds); return }
        withController { c ->
            c.seekTo(com.nostrvault.service.audio.AudioPlaybackRules.skipTarget(c.currentPosition, seconds, c.duration.takeIf { it > 0 }))
            sync()
        }
    }
    fun next() = withController { if (it.hasNextMediaItem()) it.seekToNextMediaItem() }

    /** Back to the previous song, or to the start of this one after a few seconds. */
    fun previous() = withController { c ->
        if (_current.value?.isLive == true) return@withController
        if (c.currentPosition > 3000 || !c.hasPreviousMediaItem()) c.seekTo(0) else c.seekToPreviousMediaItem()
    }

    fun seekTo(ms: Long) = withController { it.seekTo(ms.coerceAtLeast(0)) }

    /** Stops and clears the queue; the mini player goes away. */
    fun stop() {
        noteResume(flush = true)
        // ✕ on a web page closes it: paused, blanked and let go.
        if (_current.value?.isWeb == true) {
            com.nostrvault.ui.screens.browser.WebAudioSession.close()
            return
        }
        queue = emptyList()
        _isShuffled.value = false
        unshuffledQueue = emptyList()
        _liveStream.value = null
        _current.value = null
        dropHanded()
        withController { c ->
            c.stop()
            c.clearMediaItems()
        }
    }
}
