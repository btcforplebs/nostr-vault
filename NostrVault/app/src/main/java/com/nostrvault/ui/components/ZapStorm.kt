package com.nostrvault.ui.components

import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect

/**
 * Zapathon mode (Logen 2026-12-31): every zap the wallet confirms plays the
 * whole storm, even ten in a row on different posts. Nothing here skips,
 * throttles or cuts a storm short; these are the rules for where a storm
 * lands and how several on screen at once add up, kept apart from drawing
 * so they can be tested.
 */
object ZapStorm {

    /**
     * Where a strike lands this frame: the zapped post's bolt while it is on
     * screen; else where it was last seen; else, for a post that had already
     * scrolled away (or a profile zap) when the wallet answered, the middle
     * of the screen, so the storm still plays.
     */
    fun end(target: Rect?, lastSeen: Offset?, stage: Rect): Offset =
        target?.takeIf { !it.isEmpty }?.center ?: lastSeen ?: stage.center

    /**
     * Where a strike takes off: your avatar in the bottom bar, else roughly
     * where it sits ([bottomInsetPx] up from the bottom, centered).
     */
    fun origin(avatar: Rect?, stage: Rect, halfPx: Float, bottomInsetPx: Float): Rect {
        avatar?.takeIf { it.width > 0f }?.let { return it }
        if (stage.isEmpty) return Rect.Zero
        val cx = stage.center.x
        val cy = stage.bottom - bottomInsetPx
        return Rect(cx - halfPx, cy - halfPx, cx + halfPx, cy + halfPx)
    }

    /** What the whole screen shows this frame for every storm in progress. */
    data class Screen(
        /** Any strike's return stroke is slamming white right now. */
        val flash: Boolean,
        /** 0..1, the edge glow around the screen. */
        val edge: Float,
    )

    /**
     * The screen-wide part of all storms in progress, [elapsed] seconds into
     * each. Storms stack: each draws its own bolt and burst, but they share
     * one flash and one edge glow, the brightest of them, so five at once
     * look like a storm, not a white-out, and a new one restarts the glow
     * at full strength.
     */
    fun screen(elapsed: List<Double>): Screen {
        var flash = false
        var edge = 0.0
        for (e in elapsed) {
            val frame = ZapBolt.frame(e)
            if (frame.flash) flash = true
            frame.glow?.let { edge = maxOf(edge, ZapBolt.glowStrength(it)) }
        }
        return Screen(flash, edge.toFloat().coerceIn(0f, 1f))
    }
}
