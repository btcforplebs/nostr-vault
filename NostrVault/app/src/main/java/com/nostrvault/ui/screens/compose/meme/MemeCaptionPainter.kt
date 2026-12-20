package com.nostrvault.ui.screens.compose.meme

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Typeface
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import androidx.core.content.res.ResourcesCompat
import com.nostrvault.R

/**
 * Classic meme lettering: Anton (OFL, res/font/anton_regular.ttf) in white
 * capitals with a black outline, centred. The editor and the exported file
 * both draw through [draw], so what you see is what posts.
 */
class MemeCaptionPainter(private val typeface: Typeface) {

    /** Draws [box] on a [w] x [h] picture. [placeholder] shows dimmed when the box is empty. */
    fun draw(canvas: Canvas, box: MemeTextBox, w: Float, h: Float, placeholder: String? = null, alpha: Float = 1f) {
        val shown = if (box.hasText) box.text.uppercase() else placeholder ?: return
        val size = box.fontSize * w
        val layoutWidth = maxOf(1, (box.width * w).toInt())
        val fill = paint(size).apply {
            color = Color.WHITE
            this.alpha = ((if (box.hasText) 1f else 0.6f) * alpha * 255).toInt()
        }
        val stroke = paint(size).apply {
            color = Color.BLACK
            style = Paint.Style.STROKE
            strokeJoin = Paint.Join.ROUND
            strokeMiter = 2f
            // Half of the stroke falls outside the letter.
            strokeWidth = maxOf(2f, size * STROKE_RATIO * 2)
            this.alpha = (alpha * 255).toInt()
        }
        val strokeLayout = layout(shown, stroke, layoutWidth)
        val fillLayout = layout(shown, fill, layoutWidth)
        canvas.save()
        canvas.translate(box.cx * w - layoutWidth / 2f, box.cy * h - fillLayout.height / 2f)
        strokeLayout.draw(canvas)
        fillLayout.draw(canvas)
        canvas.restore()
    }

    /** The height [box]'s text takes on a [w]-wide picture, for its hit area. */
    fun height(box: MemeTextBox, w: Float, placeholder: String): Float {
        val shown = if (box.hasText) box.text.uppercase() else placeholder
        return layout(shown, paint(box.fontSize * w), maxOf(1, (box.width * w).toInt())).height.toFloat()
    }

    private fun paint(size: Float) = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = this@MemeCaptionPainter.typeface
        textSize = size
    }

    private fun layout(text: String, paint: TextPaint, width: Int): StaticLayout =
        StaticLayout.Builder.obtain(text, 0, text.length, paint, width)
            .setAlignment(Layout.Alignment.ALIGN_CENTER)
            .setLineSpacing(0f, LINE_SPACING)
            .setIncludePad(false)
            .build()

    companion object {
        const val STROKE_RATIO = 0.07f
        const val LINE_SPACING = 0.95f

        @Volatile private var anton: Typeface? = null

        fun of(context: Context): MemeCaptionPainter {
            val face = anton ?: (ResourcesCompat.getFont(context, R.font.anton_regular) ?: Typeface.DEFAULT_BOLD)
                .also { anton = it }
            return MemeCaptionPainter(face)
        }
    }
}
