package com.nostrvault.ui.screens.browser

import android.os.Handler
import android.os.Looper
import android.webkit.WebView
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue

/**
 * Keeps one minimized browser page alive so its sound plays on (Audio plan B9 PR 4; iOS: WebAudioSession.swift).
 *
 * - Minimize asks the page ([WebMediaDriver]) whether it plays. A page that never played closes, as Done does
 *   (Logen 2026-12-01: no silent pill). A page that played is kept here after its activity finishes, its WebView
 *   on the application context ([InAppBrowserModel.detach]) and not paused.
 * - Reopen: [InAppBrowserActivity] takes the same model back ([takeForReopen]); the page is never reloaded.
 * - Close (the pill's ✕): pause through the driver, then [InAppBrowserModel.close] (blank, wipe, destroy).
 * - One page at a time: opening any link closes the minimized page first, so a hidden mesh page never runs while
 *   another page has the WebView-wide [MeshProxy].
 *
 * Main thread only. The pill, the media session and the lock screen are PR 5 ([onState]).
 */
internal object WebAudioSession {
    /** Off until the pill (PR 5) and the device spike: nothing could reopen a minimized page before. */
    @Volatile var minimizeEnabled = false

    private const val POLL_MS = 500L

    /** The minimized page, if any. */
    var model by mutableStateOf<InAppBrowserModel?>(null)
        private set
    /** What the minimized page last reported. */
    var state by mutableStateOf<WebMediaState?>(null)
        private set

    /** Each answer of the minimized page, for the player (PR 5). */
    var onState: ((InAppBrowserModel, WebMediaState) -> Unit)? = null
    /** The page left the player: reopened or closed. */
    var onDetached: (() -> Unit)? = null

    private val main = Handler(Looper.getMainLooper())
    /** Counts commands; a poll that set out before the latest one answers with the page as it was, and is dropped. */
    private var commandCount = 0

    /** Runs [command] in the page's main frame and hands back its answer. */
    fun run(webView: WebView, command: WebMediaDriver.Command, seconds: Double? = null, done: (WebMediaState?) -> Unit) {
        runCatching {
            webView.evaluateJavascript(WebMediaDriver.expression(command, seconds)) { done(WebMediaState.fromEvaluateResult(it)) }
        }.onFailure { done(null) }
    }

    /**
     * Minimize: keeps [page] when it has played, else closes it. [finish] takes the browser screen away either way;
     * [kept] says which, before the activity finishes.
     */
    fun minimize(page: InAppBrowserModel, finish: (kept: Boolean) -> Unit) {
        run(page.webView, WebMediaDriver.Command.STATE) { answer ->
            if (!WebAudioRules.keepsOnMinimize(answer)) {
                finish(false)
                return@run
            }
            model?.takeIf { it !== page }?.let { close() }
            model = page
            state = answer
            page.detach()
            finish(true)
            answer?.let { onState?.invoke(page, it) }
            schedulePoll(page)
        }
    }

    /** The browser shows the minimized page again; it is no longer minimized. */
    fun takeForReopen(): InAppBrowserModel? {
        val page = model ?: return null
        stopPolling()
        model = null
        state = null
        onDetached?.invoke()
        return page
    }

    /** The pill's ✕, and any new link (one page at a time). */
    fun close() {
        val page = model ?: return
        stopPolling()
        model = null
        state = null
        onDetached?.invoke()
        run(page.webView, WebMediaDriver.Command.PAUSE) { main.post { page.close() } }
    }

    fun play() = send(WebMediaDriver.Command.PLAY)
    fun pause() = send(WebMediaDriver.Command.PAUSE)
    fun skip(seconds: Double) = send(WebMediaDriver.Command.SEEK_BY, seconds)
    fun seekTo(seconds: Double) = send(WebMediaDriver.Command.SEEK_TO, seconds)

    private fun send(command: WebMediaDriver.Command, seconds: Double? = null) {
        val page = model ?: return
        commandCount++
        run(page.webView, command, seconds) { answer -> publish(page, answer) }
    }

    private fun publish(page: InAppBrowserModel, answer: WebMediaState?) {
        if (model !== page || answer == null) return
        state = answer
        onState?.invoke(page, answer)
    }

    private val poll = Runnable { pollOnce() }

    private fun schedulePoll(page: InAppBrowserModel) {
        main.removeCallbacks(poll)
        if (model === page) main.postDelayed(poll, POLL_MS)
    }

    private fun pollOnce() {
        val page = model ?: return
        val sentAfter = commandCount
        run(page.webView, WebMediaDriver.Command.STATE) { answer ->
            if (commandCount == sentAfter) publish(page, answer)
            schedulePoll(page)
        }
    }

    private fun stopPolling() = main.removeCallbacks(poll)
}
