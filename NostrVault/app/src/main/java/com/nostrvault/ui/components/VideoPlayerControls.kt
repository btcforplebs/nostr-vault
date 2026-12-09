package com.nostrvault.ui.components

import com.nostrvault.service.audio.AudioPlaybackRules

/**
 * The full-screen video player's extra controls, as rules: speed, the 10 s
 * jumps, and what a live stream leaves out. The same lists and steps as iOS
 * `VideoPlayerControls.swift` (Logen 2026-12-05: jumps are 10 s, speeds
 * are Apple's video list). Views: the jump row in [VideoControlRail].
 */
internal object VideoPlayerControls {
    /** Speeds offered, in menu order. */
    val speeds: List<Float> = listOf(0.5f, 1f, 1.25f, 1.5f, 2f)

    /** How far the back and forward buttons jump. */
    const val JUMP_SECONDS: Double = 10.0

    /** "1×", "1.25×", "0.5×". */
    fun speedLabel(rate: Float): String = AudioPlaybackRules.speedLabel(rate)

    /** A rate the player may use: on the list, otherwise 1×. */
    fun clampedSpeed(rate: Float): Float = speeds.firstOrNull { kotlin.math.abs(it - rate) < 0.001f } ?: 1f

    /**
     * Where a jump from [currentMs] lands: [JUMP_SECONDS] back or forward,
     * never before the start, and never past the end when the length is known.
     */
    fun jumpTarget(currentMs: Long, forward: Boolean, durationMs: Long): Long =
        AudioPlaybackRules.skipTarget(
            currentMs.coerceAtLeast(0),
            if (forward) JUMP_SECONDS else -JUMP_SECONDS,
            durationMs.takeIf { it > 0 },
        )

    /** "0:42", "59:59", "1:10:00": h:mm:ss from an hour up, m:ss below. Negative counts as 0. */
    fun clock(ms: Long): String {
        val total = ms.coerceAtLeast(0) / 1000
        val h = total / 3600
        val m = total % 3600 / 60
        val s = total % 60
        return if (h > 0) "%d:%02d:%02d".format(h, m, s) else "%d:%02d".format(m, s)
    }

    /** A live stream has no speed, jumps or seeking: it plays at the broadcast's edge. */
    fun showsSpeedAndJumps(isLive: Boolean): Boolean = !isLive
}
