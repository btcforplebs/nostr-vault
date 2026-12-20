package com.nostrvault.ui.screens.compose.meme

import android.graphics.Bitmap
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.OpenInFull
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import kotlin.math.abs
import kotlin.math.roundToInt

const val MEME_PLACEHOLDER = "TAP TO TYPE"

/**
 * The picture with its captions, [sizePx] big. Tap a box to select it, drag
 * to move, pinch or pull the corner handle to resize; tapping the picture
 * deselects. On a GIF, [frame] is the frame shown and captions outside their
 * show range at [fraction] are drawn faint.
 */
@Composable
fun MemeCanvas(
    picture: MemePicture,
    frame: Int,
    fraction: Float,
    boxes: List<MemeTextBox>,
    selectedId: String?,
    painter: MemeCaptionPainter,
    sizePx: IntSize,
    accent: Color,
    onSelect: (String) -> Unit,
    onDeselect: () -> Unit,
    onChange: (MemeTextBox) -> Unit,
    contentDescription: String,
) {
    val density = LocalDensity.current
    val w = sizePx.width.toFloat()
    val h = sizePx.height.toFloat()
    val minHit = with(density) { 44.dp.toPx() }
    val currentBoxes by rememberUpdatedState(boxes)
    val currentOnChange by rememberUpdatedState(onChange)
    val currentOnSelect by rememberUpdatedState(onSelect)
    val currentOnDeselect by rememberUpdatedState(onDeselect)

    // One bitmap reused for every GIF frame; a still draws its own.
    val frameBitmap = remember(picture) {
        (picture as? MemePicture.Animated)?.let { Bitmap.createBitmap(it.width, it.height, Bitmap.Config.ARGB_8888) }
    }
    DisposableEffect(frameBitmap) { onDispose { frameBitmap?.recycle() } }
    val stillImage = remember(picture) { (picture as? MemePicture.Still)?.bitmap?.asImageBitmap() }
    val frameImage = remember(frameBitmap) { frameBitmap?.asImageBitmap() }

    fun rectOf(box: MemeTextBox): Rect {
        val th = painter.height(box, w, MEME_PLACEHOLDER)
        // Centred on the text where the painter really draws it (kept inside the picture).
        val textMid = painter.top(box.cy * h, th, h) + th / 2
        val bh = maxOf(minHit, th + 8f)
        val bw = maxOf(minHit, box.width * w)
        return Rect(Offset(box.cx * w - bw / 2, textMid - bh / 2), Size(bw, bh))
    }

    Box(Modifier.size(with(density) { sizePx.width.toDp() }, with(density) { sizePx.height.toDp() })) {
        Canvas(
            Modifier
                .size(with(density) { sizePx.width.toDp() }, with(density) { sizePx.height.toDp() })
                .semantics { this.contentDescription = contentDescription }
                .pointerInput(sizePx) {
                    awaitEachGesture {
                        val down = awaitFirstDown(requireUnconsumed = false)
                        val hit = currentBoxes.lastOrNull { rectOf(it).contains(down.position) }
                        var moved = false
                        var pan = Offset.Zero
                        var zoom = 1f
                        while (true) {
                            val event = awaitPointerEvent()
                            if (hit != null) {
                                pan += event.calculatePan()
                                zoom *= event.calculateZoom()
                                if (!moved && (pan.getDistance() > viewConfiguration.touchSlop || abs(zoom - 1f) > 0.03f)) {
                                    moved = true
                                    currentOnSelect(hit.id)
                                }
                                if (moved) {
                                    val next = hit.movedTo(hit.cx + pan.x / w, hit.cy + pan.y / h)
                                    currentOnChange(if (zoom != 1f) next.scaled(zoom, hit) else next)
                                    event.changes.forEach { it.consume() }
                                }
                            }
                            if (event.changes.none { it.pressed }) break
                        }
                        if (!moved) {
                            if (hit != null) currentOnSelect(hit.id) else currentOnDeselect()
                        }
                    }
                },
        ) {
            when (picture) {
                is MemePicture.Still -> drawImage(stillImage!!, dstSize = IntSize(sizePx.width, sizePx.height))
                is MemePicture.Animated -> {
                    val gif = picture.gif
                    frameBitmap!!.setPixels(gif.frames[frame.coerceIn(0, gif.frames.lastIndex)], 0, gif.width, 0, 0, gif.width, gif.height)
                    drawImage(frameImage!!, dstSize = IntSize(sizePx.width, sizePx.height))
                }
            }
            val animated = picture is MemePicture.Animated
            drawIntoCanvas { c ->
                boxes.forEach { box ->
                    val showing = !animated || box.showsAt(fraction)
                    painter.draw(c.nativeCanvas, box, w, h, MEME_PLACEHOLDER, alpha = if (showing) 1f else 0.3f)
                }
            }
            boxes.firstOrNull { it.id == selectedId }?.let { box ->
                val r = rectOf(box)
                drawRect(
                    Color.Black.copy(alpha = 0.6f), r.topLeft, r.size,
                    style = Stroke(width = 3f, pathEffect = PathEffect.dashPathEffect(floatArrayOf(18f, 12f))),
                )
                drawRect(
                    Color.White, r.topLeft, r.size,
                    style = Stroke(width = 1.5f * density.density, pathEffect = PathEffect.dashPathEffect(floatArrayOf(18f, 12f))),
                )
            }
        }
        boxes.firstOrNull { it.id == selectedId }?.let { box ->
            val r = rectOf(box)
            ResizeHandle(
                at = IntOffset((r.right - minHit / 2).roundToInt(), (r.bottom - minHit / 2).roundToInt()),
                accent = accent,
                box = box,
                canvasWidth = w,
                onChange = onChange,
            )
        }
    }
}

/**
 * The corner dot (22 dp, 44 dp to touch). Dragging it right or down grows the
 * box from its centre: the factor is the new half-width over the old.
 */
@Composable
private fun ResizeHandle(at: IntOffset, accent: Color, box: MemeTextBox, canvasWidth: Float, onChange: (MemeTextBox) -> Unit) {
    val current by rememberUpdatedState(box)
    val change by rememberUpdatedState(onChange)
    Box(
        Modifier
            .offset { at }
            .size(44.dp)
            .pointerInput(box.id) {
                var start: MemeTextBox? = null
                var grow = 0f
                detectDragGestures(
                    onDragStart = { start = current; grow = 0f },
                    onDragEnd = { start = null },
                    onDragCancel = { start = null },
                ) { pointer, drag ->
                    pointer.consume()
                    val s = start ?: return@detectDragGestures
                    grow += (drag.x + drag.y) / 2
                    val half = maxOf(1f, s.width * canvasWidth / 2)
                    change(current.scaled((half + grow) / half, s))
                }
            }
            .semantics { this.contentDescription = "Resize text box" },
    ) {
        Box(
            Modifier
                .padding(11.dp)
                .size(22.dp)
                .background(accent, CircleShape)
                .border(2.dp, Color.White, CircleShape),
        ) {
            Icon(
                Icons.Filled.OpenInFull, null, tint = Color.White,
                modifier = Modifier.padding(4.dp).size(14.dp),
            )
        }
    }
}
