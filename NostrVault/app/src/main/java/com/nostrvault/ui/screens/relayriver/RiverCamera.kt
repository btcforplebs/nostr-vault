package com.nostrvault.ui.screens.relayriver

import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.ln
import kotlin.math.min

/** Looks at the river: pan, pinch and fly. Sizes and screen points are pixels. iOS `RiverCamera`. */
internal class RiverCamera {
    data class Look(val center: Offset, val zoom: Float)

    var center = Offset(RiverLayout.MIN_WIDTH / 2, RiverLayout.CORE_Y)
    var zoom = 1f
        private set
    private var goal: Look? = null
    val flying: Boolean get() = goal != null
    /** Where it is, or is on its way to. */
    val heading: Look get() = goal ?: Look(center, zoom)

    /** Screen pixels per world point. */
    fun scale(size: Size): Float = zoom * size.height / RiverLayout.HEIGHT

    fun screen(p: Offset, size: Size): Offset = (p - center) * scale(size) + Offset(size.width / 2, size.height / 2)

    fun world(p: Offset, size: Size): Offset = (p - Offset(size.width / 2, size.height / 2)) / scale(size) + center

    fun stop() { goal = null }

    fun fly(to: Offset, zoom: Float, animated: Boolean = true) {
        val look = Look(to, zoom.coerceIn(MIN_ZOOM, MAX_ZOOM))
        if (animated) { goal = look } else land(look)
    }

    private fun land(look: Look) {
        center = look.center
        zoom = look.zoom
        goal = null
    }

    /** Moves the river with a finger; never off the river. */
    fun drag(by: Offset, size: Size, width: Float) {
        goal = null
        settle(center - by / scale(size), width)
    }

    /** The world point under the fingers stays under them. */
    fun pinch(to: Float, holding: Offset, at: Offset, size: Size, width: Float) {
        goal = null
        zoom = to.coerceIn(MIN_ZOOM, MAX_ZOOM)
        settle(holding - (at - Offset(size.width / 2, size.height / 2)) / scale(size), width)
    }

    private fun settle(at: Offset, width: Float) {
        center = Offset(at.x.coerceIn(0f, width), at.y.coerceIn(0f, RiverLayout.HEIGHT))
    }

    fun step(dt: Double) {
        val goal = goal ?: return
        val k = 1 - exp(-dt.coerceIn(0.0, 0.05).toFloat() * 5.5f)
        zoom = exp(ln(zoom) + (ln(goal.zoom) - ln(zoom)) * k)
        center = RiverLayout.mix(center, goal.center, k)
        if (abs(zoom / goal.zoom - 1) < 0.002f && RiverLayout.distance(center, goal.center) * zoom < 0.3f) land(goal)
    }

    companion object {
        const val MIN_ZOOM = 0.85f
        const val MAX_ZOOM = 8f

        /** Zoom that shows all of [area] between the top bar and the dock. */
        fun fit(area: Rect, size: Size): Float {
            if (size.height <= 0) return 1f
            val base = size.height / RiverLayout.HEIGHT
            return min(size.width * 0.94f / (area.width * base), size.height * 0.62f / (area.height * base))
        }
    }
}
