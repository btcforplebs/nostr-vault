package com.nostrvault.service.audio

import kotlinx.serialization.Serializable

/**
 * Where an item in the app's one player comes from (Audio plan B2). Live streams and minimized clips keep their own
 * flags (`isLive`, `isVideo`) and have no source. iOS: AudioSource in AudioPlaybackRules.swift.
 */
sealed interface AudioSource {
    /** A song from Wavlake's catalog (today's Music tab). */
    data object Wavlake : AudioSource
    /** A Nostr music event, by its address `kind:pubkey:d` (B3). */
    data class NostrTrack(val address: String) : AudioSource
    /** A podcast episode, by its feed's item guid. */
    data class Episode(val guid: String) : AudioSource
    /** Sound from a minimized page in the in-app browser (B9). */
    data object Web : AudioSource

    /** Talk and web pages skip by seconds instead of song to song, the way podcast apps do. */
    val skipsBySeconds: Boolean get() = this is Episode || this == Web

    /** Speed is for episodes; the page driver only plays, pauses and seeks. */
    val allowsSpeed: Boolean get() = this is Episode

    /** An episode picks up where you left it. A web page keeps its own place, and songs start over. */
    val remembersPosition: Boolean get() = this is Episode
}

/** Speed and skip for episodes and web pages. iOS: AudioPlaybackRules. */
object AudioPlaybackRules {
    /** Speeds the speed button steps through, in order. */
    val speeds = listOf(1f, 1.25f, 1.5f, 1.75f, 2f)
    /** Back 15 s, forward 30 s: the usual podcast-app pair. */
    const val SKIP_BACK_SECONDS = 15.0
    const val SKIP_FORWARD_SECONDS = 30.0

    /** The next speed after [rate], back to 1x after 2x. A speed off the list goes to the next one above it. */
    fun nextSpeed(rate: Float): Float = speeds.firstOrNull { it > rate + 0.001f } ?: speeds[0]

    /** A rate the player may use: on the list, otherwise 1x. */
    fun clampedSpeed(rate: Float): Float = if (rate in speeds) rate else 1f

    /** "1x", "1.25x". */
    fun speedLabel(rate: Float): String =
        (if (rate == rate.toInt().toFloat()) rate.toInt().toString() else rate.toString().trimEnd('0')) + "×"

    /** Where a skip of [by] seconds from [current] lands: never before the start, never past a known end. */
    fun skipTarget(currentMs: Long, bySeconds: Double, durationMs: Long?): Long {
        val target = (currentMs + (bySeconds * 1000).toLong()).coerceAtLeast(0)
        return if (durationMs != null && durationMs > 0) target.coerceAtMost(durationMs) else target
    }
}

/**
 * Where each episode was left, so it picks up there next time. Kept small: a place under 15 s, or within 30 s of the
 * end (finished), is dropped, and only the newest 300 are kept. iOS: AudioResumePositions.
 */
@Serializable
data class AudioResumePositions(val entries: Map<String, Entry> = emptyMap()) {
    @Serializable
    data class Entry(val seconds: Double, val savedAt: Long)

    fun position(id: String): Double? = entries[id]?.seconds

    /** Records [seconds] into item [id] of length [durationSeconds] (0 or null when not known yet). */
    fun record(id: String, seconds: Double, durationSeconds: Double?, nowMs: Long = System.currentTimeMillis()): AudioResumePositions {
        val finished = durationSeconds != null && durationSeconds.isFinite() && durationSeconds > 0 &&
            seconds >= durationSeconds - FINISHED_MARGIN_SECONDS
        if (!seconds.isFinite() || seconds < MINIMUM_SECONDS || finished) return finish(id)
        val next = entries + (id to Entry(seconds, nowMs))
        if (next.size <= LIMIT) return copy(entries = next)
        val keep = next.entries.sortedByDescending { it.value.savedAt }.take(LIMIT).associate { it.key to it.value }
        return copy(entries = keep)
    }

    /** Played to the end: next time starts over. */
    fun finish(id: String): AudioResumePositions = if (id in entries) copy(entries = entries - id) else this

    companion object {
        const val MINIMUM_SECONDS = 15.0
        const val FINISHED_MARGIN_SECONDS = 30.0
        const val LIMIT = 300
    }
}
