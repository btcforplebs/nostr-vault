package com.nostrvault.ui.screens.feed

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.unit.dp
import com.nostrvault.ui.theme.rememberFillOnce

/** The two sides of the pill, and of the Zaps page. */
enum class ZapSide { TO_YOU, SENT }

/**
 * Where things sit in the lightning pill, in dp. It is always full and the
 * bolt stands where the two sides meet: at to you / (to you + you zapped).
 * Same numbers on every platform.
 */
internal object ZapPillShape {
    const val HEIGHT = 54f
    /** Room above and below for the bolt, which is taller than the pill. */
    const val OVERHANG = 12f
    const val RIM = 5f
    /** The smaller side never gets thinner than this, so a few sats can still be seen and tapped. */
    const val MIN_SIDE = 32f
    /** From the far end, with only one side. */
    const val END = 13f
    /** The bolt's outline around its middle, on the slant the two colours meet at. */
    val BOLT = listOf(9f to -36f, -15f to 5f, -2f to 5f, -9f to 36f, 15f to -5f, 2f to -5f)
    /** How far the seam leans to each side of the bolt's middle. */
    const val LEAN = 7.5f

    /** The bolt's middle in a pill [width] wide. In the pill's middle when a side is unknown or both are 0. */
    fun boltX(width: Float, toYou: Long?, sent: Long?): Float {
        val left = RIM
        val right = width - RIM
        if (toYou == null || sent == null || (toYou <= 0 && sent <= 0)) return width / 2
        if (sent <= 0) return right - END
        if (toYou <= 0) return left + END
        val at = left + (right - left) * (toYou.toDouble() / (toYou.toDouble() + sent)).toFloat()
        return maxOf(left + MIN_SIDE, minOf(right - MIN_SIDE, at))
    }

    /** The side a tap at [x] is on, or null where the pill is empty. */
    fun sideAt(x: Float, width: Float, toYou: Long?, sent: Long?): ZapSide? = when {
        toYou == null || sent == null -> if (x < width / 2) ZapSide.TO_YOU else ZapSide.SENT
        toYou <= 0 && sent <= 0 -> null
        sent <= 0 -> ZapSide.TO_YOU
        toYou <= 0 -> ZapSide.SENT
        else -> if (x < boltX(width, toYou, sent)) ZapSide.TO_YOU else ZapSide.SENT
    }
}

private val Rim = listOf(0f to Color(0xFFA8825A), 0.6f to Color(0xFF5A4431), 1f to Color(0xFF3A2A1D)).toTypedArray()
private val Gold = listOf(0f to Color(0xFFF8B658), 0.5f to Color(0xFFF2A33A), 1f to Color(0xFFDD8D25)).toTypedArray()
private val Ember = listOf(0f to Color(0xFFE85B22), 0.5f to Color(0xFFD9480F), 1f to Color(0xFFBD3C0A)).toTypedArray()

/** The lightning pill. A picture only: TalkBack reads the numbers under it. */
@Composable
internal fun ZapPill(toYou: Long?, sent: Long?, onTap: (ZapSide) -> Unit, modifier: Modifier = Modifier) {
    val fill by rememberFillOnce()
    Canvas(
        modifier
            .fillMaxWidth()
            .height((ZapPillShape.HEIGHT + 2 * ZapPillShape.OVERHANG).dp)
            .clearAndSetSemantics { }
            .pointerInput(toYou, sent) {
                detectTapGestures { at -> ZapPillShape.sideAt(at.x.toDp().value, size.width.toDp().value, toYou, sent)?.let(onTap) }
            },
    ) {
        // Drawn in dp, so the numbers here are the ones in the design.
        scale(density, pivot = Offset.Zero) { drawPill(size.width / density, toYou, sent, fill) }
    }
}

private fun DrawScope.drawPill(width: Float, toYou: Long?, sent: Long?, fill: Float) {
    val shape = ZapPillShape
    val top = shape.OVERHANG
    val bottom = top + shape.HEIGHT
    val mid = width / 2
    val unknown = toYou == null || sent == null
    val empty = !unknown && toYou!! <= 0 && sent!! <= 0
    val target = shape.boltX(width, toYou, sent)
    val bolt = mid + (target - mid) * fill

    drawRoundRect(
        Brush.linearGradient(*Rim, start = Offset(0f, top), end = Offset(width / 4, bottom)),
        topLeft = Offset(0f, top), size = Size(width, shape.HEIGHT), cornerRadius = CornerRadius(shape.HEIGHT / 2),
        alpha = if (empty) 0.6f else 1f,
    )
    val inside = Rect(shape.RIM, top + shape.RIM, width - shape.RIM, bottom - shape.RIM)
    val round = Path().apply { addRoundRect(RoundRect(inside, CornerRadius(inside.height / 2))) }
    drawPath(round, Color(0xFF0D0804))

    clipPath(round) {
        val dim = if (unknown) 0.55f else 1f
        // The colours meet on the bolt's own slant, under it.
        fun left(edge: Float) = Path().apply {
            moveTo(-6f, top); lineTo(edge + shape.LEAN, top); lineTo(edge - shape.LEAN, bottom); lineTo(-6f, bottom); close()
        }
        fun right(edge: Float) = Path().apply {
            moveTo(width + 6f, top); lineTo(edge + shape.LEAN, top); lineTo(edge - shape.LEAN, bottom); lineTo(width + 6f, bottom); close()
        }
        // Each side fills from its own end. One alone goes past the bolt to the other end.
        val leftTo = if (!unknown && sent!! <= 0) width + 20f else target
        val rightFrom = if (!unknown && toYou!! <= 0) -20f else target
        when {
            toYou == null -> clipPath(left(mid)) { stripes(width, top, bottom, dim) }
            toYou > 0 -> drawPath(left(leftTo * fill), Brush.verticalGradient(*Gold, startY = top, endY = bottom), alpha = dim)
        }
        when {
            sent == null -> clipPath(right(mid)) { stripes(width, top, bottom, dim) }
            sent > 0 -> drawPath(right(width - (width - rightFrom) * fill), Brush.verticalGradient(*Ember, startY = top, endY = bottom), alpha = dim)
        }
    }

    val centre = (top + bottom) / 2
    val outline = Path().apply {
        shape.BOLT.forEachIndexed { i, (x, y) -> if (i == 0) moveTo(bolt + x, centre + y) else lineTo(bolt + x, centre + y) }
        close()
    }
    // The dark edge keeps the two colours apart.
    drawPath(outline, Color(0xFF1C1C1E), style = Stroke(width = 5f, join = StrokeJoin.Round))
    drawPath(outline, if (empty || unknown) Color(0xFF8D7A66) else Color(0xFFFFF1D6))
}

/** Nobody could say: neither a colour nor empty. */
private fun DrawScope.stripes(width: Float, top: Float, bottom: Float, alpha: Float) {
    val rise = bottom - top
    var x = -rise
    while (x < width) {
        drawLine(Color(0xFF6B5846), Offset(x, bottom), Offset(x + rise * 0.7f, top), strokeWidth = 2.5f, alpha = alpha)
        x += 11f
    }
}
