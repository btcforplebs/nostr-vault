package com.nostrvault.ui.screens.relayriver

import android.graphics.Paint
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.Shadow
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.painter.Painter
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextMeasurer
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.components.GlobeAccent
import com.nostrvault.ui.components.GlobeLabel
import com.nostrvault.ui.components.HazeColor
import com.nostrvault.ui.components.RingColor
import com.nostrvault.ui.components.SpaceBase
import com.nostrvault.ui.theme.SuccessGreen
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * Draws one frame of the river in the globe's own ink: crisp dots and thin
 * lines on the same sky. Notes in are its blue, your posts out its orange,
 * your devices white and your groups green. iOS `RiverPainter`.
 *
 * One per screen: it keeps its buffers, so a frame of thousands of dots and
 * lines makes no garbage for them, and draws them in batches as the globe does.
 */
internal class RiverPainter(private val text: TextMeasurer) {
    /**
     * Each device's icon, in the map's order. One painter each, even for the
     * same icon: a vector painter keeps one bitmap, so drawing it at two sizes
     * in a frame garbles both.
     */
    var icons: List<Painter> = emptyList()

    /** Points or lines gathered up, then drawn in one go. */
    private class Batch {
        private var xy = FloatArray(1024)
        private var size = 0

        fun clear() { size = 0 }

        fun add(x: Float, y: Float) {
            if (size + 2 > xy.size) xy = xy.copyOf(xy.size * 2)
            xy[size++] = x
            xy[size++] = y
        }

        fun points(scope: DrawScope, paint: Paint, color: Color, diameter: Float) = draw(scope, paint, color, diameter) {
            drawPoints(xy, 0, size, paint)
        }

        fun lines(scope: DrawScope, paint: Paint, color: Color, width: Float) = draw(scope, paint, color, width) {
            drawLines(xy, 0, size, paint)
        }

        private inline fun draw(scope: DrawScope, paint: Paint, color: Color, width: Float, draw: android.graphics.Canvas.() -> Unit) {
            if (size == 0) return
            paint.color = color.toArgb()
            paint.strokeWidth = width
            scope.drawIntoCanvas { it.nativeCanvas.draw() }
        }
    }

    private val lines = Batch()
    private val lit = Batch()
    private val small = Batch()
    private val big = Batch()
    private val litDots = Batch()
    private val round = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE; strokeCap = Paint.Cap.ROUND }
    private val flat = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE; strokeCap = Paint.Cap.BUTT }
    /** What names must keep clear of: circles and names already drawn. */
    private val taken = ArrayList<Rect>()

    // This frame's.
    private lateinit var scene: RiverScene
    private var picked: RiverPick? = null
    private var size = Size.Zero
    private var dp = 1f
    private var scale = 1f
    /** Dots grow slower than the map, so they stay crisp up close. */
    private var grow = 1f
    private var topBar = 0f
    private var view = Rect.Zero

    /** [topBar]: how much of the top the menu covers; no names under it. */
    fun draw(scope: DrawScope, scene: RiverScene, picked: RiverPick?, topBar: Float) = with(scope) {
        this@RiverPainter.scene = scene
        this@RiverPainter.picked = picked
        this@RiverPainter.topBar = topBar
        this@RiverPainter.size = size
        dp = density
        scale = scene.camera.scale(size)
        grow = (scale / dp).pow(0.45f) * dp
        view = Rect(Offset.Zero, size).inflate(12 * dp)
        taken.clear()
        glow(screen(scene.layout.core), 0f, 70 * scale, Color.White, 0.10f)
        streams(scene.layout.inflow, RingColor, 0.24f) { scene.map.sources[it].id }
        streams(scene.layout.outflow, GlobeAccent, 0.42f) { scene.map.outlets[it].id }
        links()
        notes()
        groups()
        devices()
        outlets()
        sources()
    }

    private fun screen(p: Offset): Offset = scene.camera.screen(p, size)
    private fun screenX(x: Float) = (x - scene.camera.center.x) * scale + size.width / 2
    private fun screenY(y: Float) = (y - scene.camera.center.y) * scale + size.height / 2

    /** The current: a slow sideways sway, travelling the way the notes go. */
    private fun sway(x: Float, y: Float, loose: Float, phase: Float): Float =
        if (loose <= 0) x else x + sin(y * 0.021f - (scene.current * 0.6).toFloat() + phase * 0.22f) * 3.2f * loose

    private fun DrawScope.glow(p: Offset, from: Float, to: Float, color: Color, alpha: Float) {
        if (to <= 0) return
        drawCircle(
            Brush.radialGradient(from / to to color.copy(alpha = alpha), 1f to color.copy(alpha = 0f), center = p, radius = to),
            radius = to, center = p,
        )
    }

    // Streams

    private inline fun DrawScope.streams(strands: List<RiverLayout.Strand>, color: Color, faint: Float, id: (Int) -> String) {
        lines.clear(); lit.clear(); small.clear(); big.clear(); litDots.clear()
        val relay = picked?.relay
        for (strand in strands) {
            val isLit = relay != null && relay == id(strand.relay)
            val into = if (isLit) lit else lines
            var x = 0f
            var y = 0f
            for (i in 0 until strand.size) {
                val nx = screenX(sway(strand.xs[i], strand.ys[i], strand.loose[i], strand.phase))
                val ny = screenY(strand.ys[i])
                if (i > 0 && max(x, nx) > view.left && min(x, nx) < view.right && max(y, ny) > view.top && min(y, ny) < view.bottom) {
                    into.add(x, y)
                    into.add(nx, ny)
                }
                x = nx
                y = ny
            }
            for (i in strand.people.indices) {
                val px = screenX(sway(strand.peopleX[i], strand.peopleY[i], strand.peopleLoose[i], strand.phase))
                val py = screenY(strand.peopleY[i])
                if (!view.contains(Offset(px, py))) continue
                (if (isLit) litDots else if (i % 4 == 0) big else small).add(px, py)
            }
        }
        val fade = if (picked != null) 0.4f else 1f
        lines.lines(this, flat, color.copy(alpha = faint * fade), 0.7f * dp)
        small.points(this, round, color.copy(alpha = 0.55f * fade), 2 * grow)
        big.points(this, round, color.copy(alpha = 0.9f * fade), 3 * grow)
        lit.lines(this, flat, color.copy(alpha = 0.75f), 1.1f * dp)
        litDots.points(this, round, color, 2.8f * grow)
    }

    /** The real notes: a bright head and a short tail. */
    private fun DrawScope.notes() {
        if (scene.flights.isEmpty()) return
        small.clear(); lines.clear()
        for (flight in scene.flights) {
            val strand = flight.strand
            val d = ((scene.now - flight.born) * RiverScene.SPEED).toFloat()
            fun at(d: Float): Offset = strand.spot(max(0f, d)) { x, y, loose -> Offset(screenX(sway(x, y, loose, strand.phase)), screenY(y)) }
            val head = at(d)
            if (!view.contains(head)) continue
            val middle = at(d - 8)
            val tail = at(d - 16)
            small.add(head.x, head.y)
            lines.add(tail.x, tail.y); lines.add(middle.x, middle.y)
            lines.add(middle.x, middle.y); lines.add(head.x, head.y)
        }
        lines.lines(this, round, RingColor.copy(alpha = 0.8f), 1.3f * dp)
        small.points(this, round, Color.White, 4.2f * grow)
    }

    // The middle

    /**
     * Thin lines from this phone to your others and to your groups. Only its
     * own links: it doesn't know which of the others reach each other.
     */
    private fun DrawScope.links() {
        val core = screen(scene.layout.core)
        for (circle in scene.layout.groups) {
            drawLine(SuccessGreen.copy(alpha = 0.22f), core, screen(circle.center), strokeWidth = 0.8f * dp)
        }
        scene.layout.devices.forEachIndexed { i, p ->
            if (i == 0) return@forEachIndexed
            if (scene.map.devices[i].inReach) {
                drawLine(Color.White.copy(alpha = 0.5f), core, screen(p), strokeWidth = 1.1f * dp)
            } else {
                drawLine(Color.White.copy(alpha = 0.3f), core, screen(p), strokeWidth = dp, cap = StrokeCap.Round,
                    pathEffect = PathEffect.dashPathEffect(floatArrayOf(dp, 5 * dp)))
            }
        }
    }

    /** This phone grows with the map: the streams end at its edge, so a smaller circle would leave them in mid-air. */
    private fun deviceRadius(i: Int) = if (i == 0) RiverLayout.CORE_RADIUS * scale else RiverLayout.DEVICE_RADIUS * min(scale, 2.6f * dp)

    private fun DrawScope.devices() {
        val spots = scene.layout.devices
        for (i in spots.indices.reversed()) {
            val device = scene.map.devices[i]
            val p = screen(spots[i])
            val r = deviceRadius(i)
            if (!view.inflate(r * 2).contains(p)) continue
            val tint = if (device.inReach) Color.White else Color(0xFF8C8C8C)
            if (device.inReach) glow(p, r * 0.6f, r * 1.9f, tint, 0.35f)
            drawCircle(SpaceBase, r, p)
            drawCircle(tint.copy(alpha = 0.10f), r, p)
            val isPicked = picked == RiverPick.Device(device.id)
            drawCircle(tint.copy(alpha = if (device.inReach) 1f else 0.7f), r, p, style = Stroke((if (isPicked) 2.4f else 1.2f) * dp))
            icons.getOrNull(i)?.let { icon ->
                translate(p.x - r / 2, p.y - r / 2) { with(icon) { draw(Size(r, r), colorFilter = ColorFilter.tint(tint)) } }
            }
            taken += Rect(p, r)
        }
        // Names wait until there is room between the streams.
        val zoom = scene.camera.zoom
        val shown = RiverLayout.smooth(1.3f, 1.7f, zoom)
        if (shown <= 0) return
        spots.forEachIndexed { i, spot ->
            val p = screen(spot)
            val r = deviceRadius(i)
            val above = i > 0 && spot.y < scene.layout.core.y - 10
            val device = scene.map.devices[i]
            label(device.name, if (zoom > 1.9f) device.status else null, p.x, if (above) p.y - r - 4 * dp else p.y + r + 4 * dp,
                13f, opacity = shown, backed = true, above = above)
        }
    }

    private fun DrawScope.groups() {
        val spots = scene.layout.groups
        spots.forEachIndexed { i, spot ->
            val p = screen(spot.center)
            val r = spot.radius * scale
            if (!view.inflate(r).contains(p)) return@forEachIndexed
            val isPicked = picked == RiverPick.Group(scene.map.groups[i].id)
            drawCircle(SpaceBase, r, p)
            drawCircle(Brush.radialGradient(listOf(SuccessGreen.copy(alpha = 0.20f), SuccessGreen.copy(alpha = 0.03f)), center = p, radius = r),
                radius = r, center = p)
            // Its people, going round inside and never out: a dot each.
            small.clear(); big.clear()
            for (n in 0 until spot.people) {
                val turn = spot.turn[n] + (scene.current * (0.16 - 0.035 * (n % 3))).toFloat()
                val reach = spot.reach[n] * r
                (if (n % 4 == 0) big else small).add(p.x + cos(turn) * reach, p.y + sin(turn) * reach)
            }
            small.points(this, round, SuccessGreen.copy(alpha = 0.65f), 2.2f * grow)
            big.points(this, round, SuccessGreen, 3 * grow)
            drawCircle(SuccessGreen.copy(alpha = if (isPicked) 1f else 0.85f), r, p, style = Stroke((if (isPicked) 2.4f else 1.2f) * dp))
            taken += Rect(p, r)
        }
        val zoom = scene.camera.zoom
        // One column a side has the space beside it free for longer names.
        val oneColumn = spots.indices.all { it % 2 == 1 || spots[it].center.x == spots[0].center.x }
        spots.forEachIndexed { i, spot ->
            val p = screen(spot.center)
            val r = spot.radius * scale
            val group = scene.map.groups[i]
            label(group.name, if (zoom > 1.9f) group.members?.let { RiverMap.count(it.size, "person", "people") } else null,
                p.x, p.y + r + 4 * dp, if (zoom > 1.6f) 14f else 11.5f,
                limit = if (oneColumn) max(100 * dp, r * 4.2f) else r * 3.5f, shortens = true)
        }
    }

    // The ends

    private fun DrawScope.outlets() {
        scene.layout.outlets.forEachIndexed { i, spot ->
            val outlet = scene.map.outlets[i]
            val p = screen(spot)
            if (!view.contains(p)) return@forEachIndexed
            val r = 7 * grow
            val isPicked = picked?.relay == outlet.id
            glow(p, r * 0.5f, r * 2.4f, GlobeAccent, 0.35f)
            drawCircle(SpaceBase, r, p)
            drawCircle(GlobeAccent, r, p, style = Stroke((if (isPicked) 2.6f else 1.5f) * dp))
            drawCircle(GlobeAccent, r * 0.42f, p)
            label(outlet.name, null, p.x, p.y + r + 4 * dp, 12f, must = isPicked)
        }
    }

    private fun sourceRadius(source: RiverMap.Source) = (1.5f + min(4.5f, sqrt(source.people.size.toFloat()) * 0.42f)) * grow

    private fun DrawScope.sources() {
        val dim = if (picked != null) 0.5f else 1f
        val faint = HazeColor.copy(alpha = 0.42f * dim)
        val spots = scene.layout.sources
        val sources = scene.map.sources
        // The faint ones first, under the rest.
        for (i in sources.indices.reversed()) {
            val source = sources[i]
            val p = screen(spots[i])
            if (!view.contains(p)) continue
            val r = sourceRadius(source)
            val isPicked = picked?.relay == source.id
            if (!source.flows && !isPicked) {
                drawCircle(faint, r, p)
                continue
            }
            val a = if (isPicked) 1f else dim
            glow(p, 0f, r * 2.6f, RingColor, 0.4f * a)
            drawCircle(RingColor.copy(alpha = a), r, p)
            // Orange round a relay you post to as well: it is at both ends.
            if (source.postsHere || isPicked) {
                drawCircle((if (source.postsHere) GlobeAccent else RingColor).copy(alpha = a), r + 3 * dp, p, style = Stroke(1.4f * dp))
            }
        }
        // Most used first, so they get the room.
        val zoom = scene.camera.zoom
        sources.forEachIndexed { i, source ->
            val isPicked = picked?.relay == source.id
            if (!source.flows && zoom <= 1.5f && !isPicked) return@forEachIndexed
            val p = screen(spots[i])
            if (!view.contains(p)) return@forEachIndexed
            val people = if (zoom > 1.9f && source.people.isNotEmpty()) RiverMap.count(source.people.size, "person", "people") else null
            label(source.name, people, p.x, p.y + sourceRadius(source) + 5 * dp, 12f, opacity = if (source.flows) 1f else 0.6f, must = isPicked)
        }
    }

    private fun DrawScope.measure(words: String, points: Float, weight: FontWeight, widest: Int = Constraints.Infinity): TextLayoutResult = text.measure(
        words,
        TextStyle(color = GlobeLabel, fontSize = points.sp, fontWeight = weight, shadow = Shadow(Color.Black, blurRadius = 4 * dp)),
        softWrap = false, maxLines = 1, overflow = TextOverflow.Ellipsis, constraints = Constraints(maxWidth = widest),
    )

    /**
     * A name, only where it covers nothing already drawn, moved a little to keep
     * it off the screen's edge. [y] is its top, or its bottom when [above].
     */
    private fun DrawScope.label(
        words: String, detail: String?, at: Float, y: Float, points: Float, limit: Float = 170 * dp, opacity: Float = 1f,
        must: Boolean = false, backed: Boolean = false, above: Boolean = false, shortens: Boolean = false,
    ) {
        if (y > size.height || (y < topBar && !must)) return
        val name = measure(if (words.length > 26) words.take(25) + "…" else words, points, FontWeight.SemiBold,
            if (shortens) max(limit, 64 * dp).toInt() else Constraints.Infinity)
        if (name.size.width > max(limit, 64 * dp) && !must) return
        val under = detail?.let { measure(it, points - 2, FontWeight.Normal) }
        val width = max(name.size.width, under?.size?.width ?: 0).toFloat()
        val height = (name.size.height + (under?.size?.height ?: 0)).toFloat()
        val room = max(size.width / 2, size.width - width / 2 - 3 * dp)
        val x = at + (at.coerceIn(size.width - room, room) - at).coerceIn(-14 * dp, 14 * dp)
        val frame = Rect(Offset(x - width / 2, if (above) y - height else y), Size(width, height))
        if (!must && (frame.left <= 2 * dp || frame.right >= size.width - 2 * dp || taken.any { it.overlaps(frame) })) return
        taken += frame
        if (backed) {
            drawRoundRect(SpaceBase.copy(alpha = 0.7f * opacity), Offset(frame.left - 5 * dp, frame.top - 2 * dp),
                Size(width + 10 * dp, height + 4 * dp), CornerRadius(6 * dp))
        }
        drawText(name, topLeft = Offset(x - name.size.width / 2f, frame.top), alpha = 0.95f * opacity)
        if (under != null) drawText(under, topLeft = Offset(x - under.size.width / 2f, frame.top + name.size.height), alpha = 0.62f * opacity)
    }
}
