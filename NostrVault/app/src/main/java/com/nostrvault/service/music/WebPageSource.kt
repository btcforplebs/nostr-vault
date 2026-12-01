package com.nostrvault.service.music

import android.content.Context
import com.nostrvault.ui.screens.browser.InAppBrowserModel
import com.nostrvault.ui.screens.browser.WebAudioSession
import com.nostrvault.ui.screens.browser.WebMediaState

/**
 * Ties a minimized web page ([WebAudioSession]) to the app-wide player (Audio plan B9 PR 5): the page becomes
 * [MusicPlayer]'s one item and [MusicPlaybackService] swaps its session to a [WebPagePlayer], so the mini player,
 * the notification, the lock screen and one-at-a-time all work as for a song. iOS: MusicPlayerService.playWeb.
 */
internal object WebPageSource : WebPagePlayer.Commands {
    private var active = false

    fun install() {
        WebAudioSession.onState = { model, state -> onState(model, state) }
        WebAudioSession.onDetached = { detach() }
    }

    private fun onState(model: InAppBrowserModel, state: WebMediaState) {
        val host = runCatching { android.net.Uri.parse(model.address).host }.getOrNull().orEmpty()
        val page = pageOf(state, model.title, host)
        val track = PlayerTrack(
            id = WebPagePlayer.ID, title = page.title, artist = page.artist, artworkUrl = page.artworkUrl,
            audioUrl = "", durationSec = page.durationMs?.let { (it / 1000).toInt() }, isLive = page.live, isWeb = true,
            source = com.nostrvault.service.audio.AudioSource.Web,
        )
        if (!active) {
            active = true
            MusicPlayer.startWeb(track) { MusicPlaybackService.instance?.showWebPage(page, this) }
        } else {
            MusicPlaybackService.instance?.showWebPage(page, this)
            MusicPlayer.updateWeb(track)
        }
    }

    private fun detach() {
        if (!active) return
        active = false
        MusicPlaybackService.instance?.endWebPage()
        MusicPlayer.clearWeb()
    }

    override fun play() = WebAudioSession.play()
    override fun pause() = WebAudioSession.pause()
    override fun seekTo(seconds: Double) = WebAudioSession.seekTo(seconds)
    override fun skip(seconds: Double) = WebAudioSession.skip(seconds)
    override fun close() = WebAudioSession.close()

    /** Reopens the minimized page in the browser (the mini player's tap), on the same model. */
    fun reopen(context: Context) {
        context.startActivity(com.nostrvault.ui.screens.browser.InAppBrowserActivity.reopenIntent(context))
    }

    /**
     * What the pill shows for a page: its Media Session first, then its title, with the site's host standing in for
     * an artist. Only an http(s) artwork link is used. iOS: WebAudioRules.info.
     */
    fun pageOf(state: WebMediaState, pageTitle: String, host: String): WebPagePlayer.Page {
        val title = listOf(state.title, pageTitle, host).map { it.trim() }.firstOrNull { it.isNotEmpty() } ?: "Web page"
        val artist = listOf(state.artist, host).map { it.trim() }.firstOrNull { it.isNotEmpty() }.orEmpty()
        val art = state.artwork?.trim()?.takeIf { it.startsWith("https://", true) || it.startsWith("http://", true) }
        val duration = state.duration?.takeIf { it.isFinite() && it > 0 }?.let { (it * 1000).toLong() }
        return WebPagePlayer.Page(
            title = title, artist = if (artist == title) "" else artist, artworkUrl = art,
            playing = state.playing, positionMs = (state.currentTime * 1000).toLong().coerceAtLeast(0),
            durationMs = if (state.live) null else duration, live = state.live,
        )
    }
}
