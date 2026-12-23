package com.nostrvault.ui.components

import androidx.compose.animation.core.FiniteAnimationSpec
import androidx.compose.animation.core.animate
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.unit.IntSize
import com.nostrvault.ui.theme.Motion
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlin.math.max

/**
 * A [ZoomableBox]'s zoom and position. Fingers and springs write the same
 * three values the box draws, so a spring shows on every frame. (The springs
 * used to run on values nothing drew: a double tap waited, then jumped.)
 *
 * One move runs at a time. A new one starts from where the last one is on
 * screen, and a finger stops it there.
 */
internal class ZoomBoxState {
    var scale by mutableFloatStateOf(1f)
        private set
    var offsetX by mutableFloatStateOf(0f)
        private set
    var offsetY by mutableFloatStateOf(0f)
        private set

    var containerSize = IntSize.Zero

    private var move: Job? = null
    private var target = 1f

    val isAnimating: Boolean get() = move?.isActive == true

    /** Zoomed in enough that a finger pans the content. */
    val isZoomed: Boolean get() = scale > ZOOMED

    fun maxOffsetX(atScale: Float = scale): Float = max(0f, containerSize.width * (atScale - 1f) / 2f)
    private fun maxOffsetY(atScale: Float = scale): Float = max(0f, containerSize.height * (atScale - 1f) / 2f)

    fun reset() = place(1f, 0f, 0f)

    /** Two fingers. Goes a little under 1x, which [settle] springs back (iOS). */
    fun pinch(zoom: Float, pan: Offset) {
        val s = (scale * zoom).coerceIn(MIN_PINCH, MAX_SCALE)
        place(s, offsetX + pan.x, offsetY + pan.y)
    }

    /** One finger on zoomed content. */
    fun pan(by: Offset) = place(scale, offsetX + by.x, offsetY + by.y)

    /** Double tap: back to 1x, or 2x centred on [tap]. A tap during the move turns it round. */
    fun toggleZoom(tap: Offset, scope: CoroutineScope) {
        if ((if (isAnimating) target else scale) > ZOOMED) {
            springTo(1f, 0f, 0f, scope, Motion.pick())
        } else {
            val mx = maxOffsetX(DOUBLE_TAP_SCALE)
            val my = maxOffsetY(DOUBLE_TAP_SCALE)
            springTo(
                DOUBLE_TAP_SCALE,
                ((containerSize.width / 2f - tap.x) * (DOUBLE_TAP_SCALE - 1f)).coerceIn(-mx, mx),
                ((containerSize.height / 2f - tap.y) * (DOUBLE_TAP_SCALE - 1f)).coerceIn(-my, my),
                scope, Motion.pick(),
            )
        }
    }

    /** The fingers left: springs back to 1x, or inside the edges, if they left it outside. */
    fun settle(scope: CoroutineScope) {
        // A plain tap ends here too; it must not stop a double tap's zoom.
        if (isAnimating) return
        val s = if (isZoomed) scale else 1f
        val x = offsetX.coerceIn(-maxOffsetX(s), maxOffsetX(s))
        val y = offsetY.coerceIn(-maxOffsetY(s), maxOffsetY(s))
        if (s != scale || x != offsetX || y != offsetY) springTo(s, x, y, scope, Motion.snapBack())
    }

    private fun place(s: Float, x: Float, y: Float) {
        move?.cancel()
        scale = s
        offsetX = x.coerceIn(-maxOffsetX(s), maxOffsetX(s))
        offsetY = y.coerceIn(-maxOffsetY(s), maxOffsetY(s))
    }

    private fun springTo(s: Float, x: Float, y: Float, scope: CoroutineScope, spec: FiniteAnimationSpec<Float>) {
        move?.cancel()
        target = s
        val s0 = scale
        val x0 = offsetX
        val y0 = offsetY
        move = scope.launch {
            animate(0f, 1f, animationSpec = spec) { p, _ ->
                scale = s0 + (s - s0) * p
                offsetX = x0 + (x - x0) * p
                offsetY = y0 + (y - y0) * p
            }
        }
    }

    private companion object {
        const val ZOOMED = 1.05f
        const val DOUBLE_TAP_SCALE = 2f
        const val MAX_SCALE = 3f
        /** iOS lets a pinch go under 1x and springs it back. */
        const val MIN_PINCH = 0.7f
    }
}
