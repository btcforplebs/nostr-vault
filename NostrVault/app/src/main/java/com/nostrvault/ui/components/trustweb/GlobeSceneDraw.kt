package com.nostrvault.ui.components

import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.TextMeasurer
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlin.math.roundToInt
import com.nostrvault.ui.components.GlobeScene.Companion.LEVELS
import com.nostrvault.ui.components.GlobeScene.Slot
import com.nostrvault.ui.theme.Motion
import kotlin.math.max

// GlobeScene's drawing: what goes under the faces (stars, the threads' glow, threads), and the names over them. Split out of GlobeScene.kt.

    /** The core's glow and the stars under the threads: haze, your follows and mutuals. */
    internal fun GlobeScene.drawBack(scope: DrawScope, accent: Color) = with(scope) {
        prepare(size.width, size.height, density)
        if (!ready) return@with

        // Glow behind the core. By day a sunlit white halo with a little
        // accent at its edge: the accent alone reads as a muddy stain on the sky.
        val glowR = (coreR * 3).toFloat()
        if (glowR > 0f) {
            val glowColors = if (globeDay) {
                listOf(Color.White.copy(alpha = 0.75f), accent.copy(alpha = 0.16f), Color.Transparent)
            } else {
                listOf(accent.copy(alpha = 0.32f), Color.Transparent)
            }
            drawCircle(
                brush = Brush.radialGradient(glowColors,
                    center = Offset(originX.toFloat(), originY.toFloat()), radius = glowR),
                radius = glowR,
                center = Offset(originX.toFloat(), originY.toFloat()),
            )
        }
        fillStars(this, Slot.HAZE, HazeColor)
        fillStars(this, Slot.RING, RingColor)
        fillStars(this, Slot.MUTUAL, MutualStar)
    }

    /**
     * The threads' glow, brightening toward the front (iOS's blurred layer in
     * `GlobeScene.draw`). [blurred]: drawn into a layer [GlobeThreads.glowBlur]
     * blurs; otherwise two soft strokes stand in for the blur.
     */
    internal fun GlobeScene.drawThreadGlow(scope: DrawScope, accent: Color, blurred: Boolean) = with(scope) {
        prepare(size.width, size.height, density)
        if (!ready) return@with
        val strokes = GlobeThreads.strokes(dpPx)
        // A coloured glow on a bright sky reads heavier than on black: softer by day.
        val dayScale = if (globeDay) 0.6f else 1f
        for (level in 0 until GlobeThreads.BANDS) {
            val a = GlobeThreads.glowAlpha(level).toFloat() * dayScale
            if (glow[level].isEmpty || a <= GlobeThreads.GLOW_MIN) continue
            if (blurred) {
                drawPath(glow[level], accent.copy(alpha = a), style = strokes.glow)
            } else {
                drawPath(glow[level], accent.copy(alpha = a * 0.25f), style = strokes.softWide)
                drawPath(glow[level], accent.copy(alpha = a * 0.45f), style = strokes.softNarrow)
            }
        }
    }

    /** Threads, the hot stars, live arcs and embers: everything over the glow and under the faces. */
    internal fun GlobeScene.drawFront(scope: DrawScope, accent: Color) = with(scope) {
        prepare(size.width, size.height, density)
        if (!ready) return@with
        val dp = dpPx
        val strokes = GlobeThreads.strokes(dp)
        for (level in 0 until GlobeThreads.BANDS) {
            val a = GlobeThreads.bandAlpha(level).toFloat()
            if (!faint[level].isEmpty) drawPath(faint[level], ThreadColor.copy(alpha = a * 0.45f), style = strokes.faint)
            if (!strong[level].isEmpty) drawPath(strong[level], ThreadColor.copy(alpha = a), style = strokes.strong)
        }
        if (!dashed.isEmpty) drawPath(dashed, ThreadColor.copy(alpha = 0.7f), style = strokes.dashed)
        fillStars(this, Slot.HOT, accent)

        // Live arcs over the stars and threads, under the faces.
        val arcProjector = lastProjector
        if (arcProjector != null && arcs.board.lines.isNotEmpty()) {
            arcs.painter.drawLines(this, arcs.board, lastTick ?: nowSeconds(), Motion.isReduced, max(0.8, lastK) * dp, dp,
                arcProjector.facing, { arcProjector.project(it, 1.0) }, { key, ring -> arcPoint(key, ring) })
        }

        // Embers, in the face's own colour as iOS, cross-fading with the face
        // over them; then a soft tint behind each face that shows.
        for (spot in spots) {
            val c = Offset(spot.x.toFloat(), spot.y.toFloat())
            if (spot.emberAlpha > 0 && spot.emberR > 0) {
                drawCircle(spot.tint.copy(alpha = spot.emberAlpha.toFloat().coerceIn(0f, 1f)), radius = spot.emberR.toFloat(), center = c)
            }
            // A live ring is plain: no glow.
            if (spot.ember || spot.key in live.rings) continue
            val r = spot.r.toFloat()
            if (r <= 0f) continue
            drawCircle(
                brush = Brush.radialGradient(
                    0.6f / 1.9f to spot.tint.copy(alpha = 0.35f * spot.alpha.toFloat()),
                    1f to Color.Transparent,
                    center = c, radius = r * 1.9f,
                ),
                radius = r * 1.9f,
                center = c,
            )
        }
    }

    /**
     * One slot's stars, a batch of round points per brightness and size. Ovals
     * added to a Path were rasterised again every frame: ~3.5k on the WOT
     * tab's globe, 30 times a second (sweep 11-01).
     */
    private fun GlobeScene.fillStars(scope: DrawScope, slot: Slot, color: Color) = with(scope) {
        drawIntoCanvas { canvas ->
            for (bucket in pointOrder) {
                if (bucket.slot != slot || bucket.count == 0) continue
                pointPaint.color = color.copy(alpha = bucket.level.toFloat() / LEVELS).toArgb()
                pointPaint.strokeWidth = bucket.diameter
                canvas.nativeCanvas.drawPoints(bucket.xy, 0, bucket.count * 2, pointPaint)
            }
        }
    }

    /** The core's name. Faces and stars go unnamed on every globe (Logen, 10/15). */
    internal fun GlobeScene.drawLabels(scope: DrawScope, measurer: TextMeasurer, name: (String) -> String) = with(scope) {
        prepare(size.width, size.height, density)
        if (!ready) return@with
        val dp = dpPx
        fun label(text: String, x: Double, y: Double, sizeSp: Float, weight: FontWeight, alpha: Float) {
            val layout = measurer.measure(
                text,
                TextStyle(color = GlobeLabel, fontSize = sizeSp.sp, fontWeight = weight),
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                constraints = Constraints(maxWidth = (120 * dp).roundToInt()),
            )
            drawText(layout, topLeft = Offset((x - layout.size.width / 2.0).toFloat(), (y - layout.size.height / 2.0).toFloat()),
                alpha = alpha.coerceIn(0f, 1f))
        }
        spots.lastOrNull()?.takeIf { it.core }?.let { core ->
            label(name(core.key), core.x, core.y + core.r + 11 * dp, 13f, FontWeight.Bold, 1f)
        }
    }
