package com.nostrvault.ui.components

import androidx.compose.foundation.layout.Box
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.layoutId
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.onPlaced
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.unit.dp
import kotlin.math.roundToInt

/**
 * What a condensed line and the post it opens into both show. The first three
 * grow from one into the other. A picture never travels, as it would cross the
 * words: the line's fades where it is, the post's fades in where it belongs,
 * below them (Logen 12-23). REPLY_TO is only in the post, in the text's way.
 */
internal enum class LinePart(val travels: Boolean) { AVATAR(true), NAME(true), TEXT(true), MEDIA(false), REPLY_TO(false) }

/** One line's opening or closing. [openness] is 0 for the line and 1 for the post. */
internal class LineMove(openness: Float) {
    var openness by mutableFloatStateOf(openness)
        private set
    private var from = openness
    var opens = false
        private set

    /** Sets off for open or closed from wherever it is now. */
    fun head(open: Boolean) {
        from = openness
        opens = open
    }

    fun opennessAt(p: Float): Float = (from + ((if (opens) 1f else 0f) - from) * p).coerceIn(0f, 1f)

    fun step(p: Float) { openness = opennessAt(p) }
}

/** Where a line is, how tall both its forms are, and its move while it has one. */
internal class LineSlot {
    var move by mutableStateOf<LineMove?>(null)

    /** The top in root coordinates, as last laid out; NaN before that. */
    var top = Float.NaN
    var height = 0
    var lineHeight = 0
    var postHeight = 0
    var box: LayoutCoordinates? = null

    val line = LineSide(this, isPost = false)
    val post = LineSide(this, isPost = true)

    /** The line's thumbnail once loaded, by the photo it is of: the post shows it until the photo arrives. */
    var thumbnail: Pair<String, coil.memory.MemoryCache.Key>? = null

    fun heightAt(openness: Float): Int =
        if (lineHeight == 0 || postHeight == 0) height
        else (lineHeight + (postHeight - lineHeight) * openness).roundToInt()
}

/** One form of a line, the condensed one or the post, and where its parts are. */
internal class LineSide(val slot: LineSlot, val isPost: Boolean) {
    private class Placed(val at: LayoutCoordinates, val size: Float)

    private val parts = HashMap<LinePart, Placed>()

    fun placed(part: LinePart, at: LayoutCoordinates, size: Float) { parts[part] = Placed(at, size) }

    /** This part's place on the way between the two forms; null to leave it where it is. */
    fun transform(part: LinePart): LineMorphMath.Transform? {
        if (!part.travels) return null
        val move = slot.move ?: return null
        val box = slot.box?.takeIf { it.isAttached } ?: return null
        val a = slot.line.parts[part]?.takeIf { it.at.isAttached } ?: return null
        val b = slot.post.parts[part]?.takeIf { it.at.isAttached } ?: return null
        return LineMorphMath.transform(
            line = box.localBoundingBoxOf(a.at, clipBounds = false), lineSize = a.size,
            post = box.localBoundingBoxOf(b.at, clipBounds = false), postSize = b.size,
            openness = move.openness, isPost = isPost,
        )
    }
}

/** Set only inside a line of the main feed's cards: everywhere else a part is just itself. */
internal val LocalLineSide = compositionLocalOf<LineSide?> { null }

/**
 * Marks [part] of a line or its open post. While the line opens or closes, a
 * part that travels goes between its two places and sizes, in both forms at
 * once, so it reads as one thing growing. It is drawn there, not laid out
 * there: nothing re-wraps on the way. [size] is the font size for text.
 */
@Composable
internal fun Modifier.linePart(part: LinePart, size: Float = 0f): Modifier {
    val side = LocalLineSide.current ?: return this
    return this
        .onPlaced { side.placed(part, it, size) }
        .layout { measurable, constraints ->
            val placeable = measurable.measure(constraints)
            layout(placeable.width, placeable.height) {
                if (side.slot.move == null) placeable.place(0, 0)
                else placeable.placeWithLayer(0, 0) {
                    alpha = LineMorphMath.partAlpha(part, side.isPost, side.slot.move?.openness ?: 1f)
                    compositingStrategy = CompositingStrategy.ModulateAlpha
                    side.transform(part)?.let { t ->
                        transformOrigin = TransformOrigin(0f, 0f)
                        scaleX = t.scale
                        scaleY = t.scale
                        translationX = t.x
                        translationY = t.y
                    }
                }
            }
        }
}

/** The numbers behind [LineMorph], apart from Compose so they can be tested. */
internal object LineMorphMath {
    data class Transform(val scale: Float, val x: Float, val y: Float)

    /**
     * In turn, all on the one spring: the line's picture goes, the post comes
     * in over the line, the line goes, the post's picture comes in. The post's
     * words are wider and would run under the line's picture, so that is gone
     * first; the post is nearly all there before the line starts to go, so the
     * avatar never blinks.
     */
    fun postAlpha(openness: Float): Float = ramp(openness, 0.2f, 0.35f)
    fun lineAlpha(openness: Float): Float = 1f - ramp(openness, 0.3f, 0.45f)

    /** A part's own share, on top of its form's. */
    fun partAlpha(part: LinePart, isPost: Boolean, openness: Float): Float = when {
        part.travels -> 1f
        isPost -> ramp(openness, 0.45f, 0.85f)
        else -> 1f - ramp(openness, 0f, 0.2f)
    }

    private fun ramp(x: Float, from: Float, to: Float): Float = ((x - from) / (to - from)).coerceIn(0f, 1f)

    /**
     * How to draw a part, scaled about its own top left then moved, so that at
     * [openness] 0 it covers its place in the line and at 1 its place in the
     * post. Text scales by font size, the avatar by width.
     */
    fun transform(line: Rect, lineSize: Float, post: Rect, postSize: Float, openness: Float, isPost: Boolean): Transform? {
        if (line.width <= 0f || line.height <= 0f || post.width <= 0f || post.height <= 0f) return null
        val ratio = if (lineSize > 0f && postSize > 0f) lineSize / postSize else line.width / post.width
        val at = line.topLeft + (post.topLeft - line.topLeft) * openness
        val postScale = ratio + (1f - ratio) * openness
        return if (isPost) Transform(postScale, at.x - post.left, at.y - post.top)
        // The line's own part, kept right under the post's.
        else Transform(postScale / ratio, at.x - line.left, at.y - line.top)
    }
}

/**
 * A line and the post it opens into, in one place. At rest only one is there.
 * On the way both are, clipped to a height between the two, with the shared
 * parts travelling ([linePart]). The post stays the same composition from the
 * tap on, so nothing is swapped when the move ends.
 */
@Composable
internal fun LineMorph(
    slot: LineSlot,
    isOpen: Boolean,
    line: @Composable () -> Unit,
    post: @Composable () -> Unit,
) {
    val moving = slot.move != null
    Layout(
        content = {
            if (!isOpen || moving) CompositionLocalProvider(LocalLineSide provides slot.line) {
                Box(Modifier.layoutId(LINE)) { line() }
            }
            if (isOpen || moving) CompositionLocalProvider(LocalLineSide provides slot.post) {
                Box(Modifier.layoutId(POST)) { post() }
            }
        },
        modifier = Modifier
            .onGloballyPositioned { slot.top = it.positionInRoot().y }
            .onPlaced { slot.box = it }
            // Top and bottom only: a zap burst may reach over the sides.
            .drawWithContent {
                if (slot.move == null) drawContent()
                else clipRect(left = -SIDE_ROOM.toPx(), right = size.width + SIDE_ROOM.toPx()) { this@drawWithContent.drawContent() }
            },
    ) { measurables, constraints ->
        val lineBox = measurables.firstOrNull { it.layoutId == LINE }?.measure(constraints)
        val postBox = measurables.firstOrNull { it.layoutId == POST }?.measure(constraints)
        val move = slot.move
        slot.lineHeight = lineBox?.height ?: 0
        slot.postHeight = postBox?.height ?: 0
        val height = when {
            lineBox == null -> slot.postHeight
            postBox == null -> slot.lineHeight
            else -> slot.heightAt(move?.openness ?: if (isOpen) 1f else 0f)
        }
        slot.height = height
        layout(maxOf(lineBox?.width ?: 0, postBox?.width ?: 0), height) {
            if (move == null || lineBox == null || postBox == null) {
                (postBox ?: lineBox)?.place(0, 0)
                return@layout
            }
            // The one it is turning into is on top, so a quick second tap reaches the post.
            // ModulateAlpha: no buffer, which would cut off parts drawn past their own box.
            val placeLine = {
                lineBox.placeWithLayer(0, 0) {
                    alpha = LineMorphMath.lineAlpha(move.openness)
                    compositingStrategy = CompositingStrategy.ModulateAlpha
                }
            }
            if (!move.opens) placePost(postBox, move)
            placeLine()
            if (move.opens) placePost(postBox, move)
        }
    }
}

private fun androidx.compose.ui.layout.Placeable.PlacementScope.placePost(post: androidx.compose.ui.layout.Placeable, move: LineMove) =
    post.placeWithLayer(0, 0) {
        alpha = LineMorphMath.postAlpha(move.openness)
        compositingStrategy = CompositingStrategy.ModulateAlpha
    }

private const val LINE = "line"
private const val POST = "post"
private val SIDE_ROOM = 40.dp
