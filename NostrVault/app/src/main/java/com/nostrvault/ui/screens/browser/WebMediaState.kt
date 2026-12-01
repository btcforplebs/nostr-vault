package com.nostrvault.ui.screens.browser

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json

/**
 * What [WebMediaDriver] reports about a page's media (iOS: `WebMediaDriver.State`). `duration` is null when
 * unknown or live.
 */
@Serializable
data class WebMediaState(
    val found: Boolean = false,
    val playing: Boolean = false,
    /** The element has played at all: a page that never did closes on minimize (Logen 2026-12-01). */
    val hasPlayed: Boolean = false,
    val currentTime: Double = 0.0,
    val duration: Double? = null,
    val live: Boolean = false,
    /** "audio" or "video": a video page plays sound only in the pill. */
    val kind: String? = null,
    val title: String = "",
    val artist: String = "",
    val album: String = "",
    val artwork: String? = null,
    val mediaCount: Int = 0,
    val crossOriginFrames: Int = 0,
) {
    /** Seconds can be skipped: a known, finite length. */
    val canSeek: Boolean get() = found && !live && duration != null

    companion object {
        private val json = Json { ignoreUnknownKeys = true }

        /**
         * `evaluateJavascript` hands back the script's value as JSON, and the script's value is itself a JSON
         * string, so the answer is decoded twice. Null for anything else ("null" from a page that is gone).
         */
        fun fromEvaluateResult(raw: String?): WebMediaState? = runCatching {
            val inner = json.decodeFromString<String>(raw ?: return null)
            json.decodeFromString<WebMediaState>(inner)
        }.getOrNull()
    }
}

/** The minimize rule (iOS: WebAudioRules.swift). */
object WebAudioRules {
    /** A page that has played (or plays) stays as a pill; one that never played anything, or can't be read, closes. */
    fun keepsOnMinimize(state: WebMediaState?): Boolean = state != null && state.found && (state.playing || state.hasPlayed)
}
