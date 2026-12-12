package com.nostrvault.ui.components

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import kotlinx.coroutines.delay

/**
 * Retry for a picture that failed (media engine: retry with backoff, then
 * "Try again"). After a failure it tries again by itself after 2, 8 and 30
 * seconds while it is on screen, then waits for [tryAgain]. Put [key] in the
 * ImageRequest (`setParameter("retry", key, memoryCacheKey = null)`) so each
 * try is a fresh load. Leaving the screen cancels the waits: an off-screen
 * picture is never retried. Apple twin: the E3 fetcher's 2/8/30 s backoff.
 */
@Stable
class MediaRetry {
    var key by mutableIntStateOf(0)
        private set
    var autoTries by mutableIntStateOf(0)
        private set

    /** All automatic tries are spent; show "Try again". */
    val gaveUp: Boolean get() = autoTries >= BACKOFF_MS.size

    fun tryAgain() {
        autoTries = 0
        key++
    }

    internal fun auto() {
        autoTries++
        key++
    }

    companion object {
        val BACKOFF_MS = longArrayOf(2_000, 8_000, 30_000)
    }
}

/** A [MediaRetry] for [url]; while [failed], waits out the next backoff and loads again. */
@Composable
fun rememberMediaRetry(url: Any?, failed: Boolean): MediaRetry {
    val retry = remember(url) { MediaRetry() }
    LaunchedEffect(retry, failed, retry.autoTries) {
        if (!failed || retry.gaveUp) return@LaunchedEffect
        delay(MediaRetry.BACKOFF_MS[retry.autoTries])
        retry.auto()
    }
    return retry
}
