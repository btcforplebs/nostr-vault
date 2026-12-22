package com.nostrvault.ui.screens.compose.meme

import java.util.UUID

/**
 * One caption on a meme. Every measure is a fraction of the picture's width
 * or height, so the box sits in the same place on the phone-sized editor and
 * in the exported file. iOS: MemeTextBox.swift.
 */
data class MemeTextBox(
    val id: String = UUID.randomUUID().toString(),
    val text: String = "",
    /** Centre of the box, 0..1 across. */
    val cx: Float,
    /** Centre of the box, 0..1 down. */
    val cy: Float,
    /** Width the text wraps at, as a fraction of the picture's width. */
    val width: Float = 0.9f,
    /** Font size as a fraction of the picture's width. */
    val fontSize: Float = 0.1f,
    /**
     * On a GIF meme: when the text shows, as fractions 0..1 of the GIF's
     * length. A still meme ignores these.
     */
    val showFrom: Float = 0f,
    val showTo: Float = 1f,
) {
    val hasText: Boolean get() = text.isNotBlank()

    /** Whether the text shows at [fraction] (0..1) of the GIF's length. */
    fun showsAt(fraction: Float): Boolean = fraction >= showFrom - 1e-4f && fraction <= showTo + 1e-4f

    /** Scales by [factor] from [start] (a pinch or the corner handle). */
    fun scaled(factor: Float, start: MemeTextBox): MemeTextBox {
        val f = maxOf(0.1f, factor)
        return copy(
            width = (start.width * f).coerceIn(MIN_WIDTH, MAX_WIDTH),
            fontSize = (start.fontSize * f).coerceIn(MIN_FONT, MAX_FONT),
        )
    }

    fun movedTo(x: Float, y: Float): MemeTextBox = copy(cx = x.coerceIn(0f, 1f), cy = y.coerceIn(0f, 1f))

    /** A show range, kept in order with at least [MIN_SPAN] between its ends. */
    fun withRange(from: Float, to: Float): MemeTextBox {
        val a = from.coerceIn(0f, 1f)
        val b = to.coerceIn(0f, 1f)
        val lo = minOf(a, b).coerceAtMost(1f - MIN_SPAN)
        return copy(showFrom = lo, showTo = maxOf(maxOf(a, b), lo + MIN_SPAN))
    }

    companion object {
        const val MIN_WIDTH = 0.2f
        const val MAX_WIDTH = 1.0f
        const val MIN_FONT = 0.03f
        const val MAX_FONT = 0.3f
        const val MIN_SPAN = 0.02f

        /** Top and bottom, the classic layout, plus a middle one for three or more. */
        fun starting(count: Int): List<MemeTextBox> = when {
            count <= 1 -> listOf(MemeTextBox(cx = 0.5f, cy = 0.12f))
            count == 2 -> listOf(MemeTextBox(cx = 0.5f, cy = 0.12f), MemeTextBox(cx = 0.5f, cy = 0.88f))
            else -> listOf(
                MemeTextBox(cx = 0.5f, cy = 0.12f),
                MemeTextBox(cx = 0.5f, cy = 0.5f),
                MemeTextBox(cx = 0.5f, cy = 0.88f),
            )
        }

        /** A new box below [after], or in the middle when there is none. */
        fun added(after: MemeTextBox?): MemeTextBox =
            MemeTextBox(cx = 0.5f, cy = after?.let { minOf(0.9f, it.cy + 0.15f) } ?: 0.5f)
    }
}
