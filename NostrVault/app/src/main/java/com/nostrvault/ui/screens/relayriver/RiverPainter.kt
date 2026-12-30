package com.nostrvault.ui.screens.relayriver

import android.graphics.Paint
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.Shadow
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.painter.Painter
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextMeasurer
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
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

/** Nostr purple, as light as a thin line on the night sky needs. */
internal val MessageColor = Color(0xFFA64DFF)

/**
 * Draws one frame of the river in the globe's own ink: crisp dots and thin
 * lines on the same sky. Notes in are its blue, your messages in
 * Nostr purple, your posts out its orange, your own shape in the middle white and your group relays green. iOS `RiverPainter`.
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
    /** On the closed middle, over its name. */
    var vault: Painter? = null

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
        glow(screen(scene.layout.core), 0f, scene.unitRadius * 1.9f * scale, Color.White, 0.13f)
        streams(scene.layout.inflow, RingColor, 0.24f, messages = false) { scene.map.sources[it].id }
        streams(scene.layout.inflow, MessageColor, 0.85f, 1.1f, messages = true) { scene.map.sources[it].id }
        streams(scene.layout.outflow, GlobeAccent, 0.42f) { scene.map.outlets[it].id }
        links()
        notes()
        groups()
        unit()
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

    private inline fun DrawScope.streams(
        strands: List<RiverLayout.Strand>, color: Color, faint: Float, width: Float = 0.7f, messages: Boolean = false, id: (Int) -> String,
    ) {
        lines.clear(); lit.clear(); small.clear(); big.clear(); litDots.clear()
        val relay = picked?.relay
        for (strand in strands) {
            if (strand.messages != messages) continue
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
        lines.lines(this, flat, color.copy(alpha = faint * fade), width * dp)
        small.points(this, round, color.copy(alpha = 0.55f * fade), 2 * grow)
        big.points(this, round, color.copy(alpha = 0.9f * fade), 3 * grow)
        lit.lines(this, flat, color.copy(alpha = max(0.75f, faint)), (width + 0.4f) * dp)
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

    /** Thin lines from your group relays to the middle shape, which covers their ends. */
    private fun DrawScope.links() {
        val core = screen(scene.layout.core)
        for (circle in scene.layout.groups) {
            drawLine(SuccessGreen.copy(alpha = 0.22f), core, screen(circle.center), strokeWidth = 0.8f * dp)
        }
    }

    private val shape = Path()

    /**
     * The middle: one ten-sided shape for your vault's relay and all your
     * devices. Closed it says so; opened it grows and the devices come out of
     * its centre. It is solid, so the streams end at its edges at any size.
     */
    private fun DrawScope.unit() {
        if (scene.layout.devices.isEmpty()) return
        val p = screen(scene.layout.core)
        val r = scene.unitRadius * scale
        if (!view.inflate(r).contains(p)) return
        shape.rewind()
        for (i in 0 until RiverLayout.UNIT_SIDES) {
            val corner = p + RiverLayout.corner(i, r)
            if (i == 0) shape.moveTo(corner.x, corner.y) else shape.lineTo(corner.x, corner.y)
        }
        shape.close()
        drawPath(shape, SpaceBase)
        drawPath(shape, Brush.radialGradient(listOf(Color.White.copy(alpha = 0.20f), Color.White.copy(alpha = 0.07f)), center = p, radius = r))
        drawPath(shape, Color.White, style = Stroke(1.8f * dp, join = StrokeJoin.Round))
        val opened = scene.opened
        unitName(p, 1 - RiverLayout.smooth(0f, 0.45f, opened))
        devices(p, RiverLayout.smooth(0.25f, 0.9f, opened))
        taken += Rect(p, r)
    }

    /** Its name, sized with the shape so it always fits, and measured once. */
    private fun DrawScope.unitName(p: Offset, shown: Float) {
        if (shown <= 0) return
        val name = text.measure(
            UNIT_NAME,
            TextStyle(color = GlobeLabel, fontSize = (12.5f * dp).toSp(), lineHeight = (16 * dp).toSp(), fontWeight = FontWeight.Bold, textAlign = TextAlign.Center),
        )
        val icon = 22 * dp
        val top = p.y - (icon + 6 * dp + name.size.height) / 2
        scale(scale / dp, pivot = p) {
            vault?.let {
                translate(p.x - icon / 2, top) { with(it) { draw(Size(icon, icon), alpha = shown, colorFilter = ColorFilter.tint(Color.White)) } }
            }
            drawText(name, topLeft = Offset(p.x - name.size.width / 2f, top + icon + 6 * dp), alpha = shown)
        }
    }

    /**
     * Your devices inside it, coming out of its centre. Lines from this phone
     * to the others only: it doesn't know which of those reach each other.
     */
    private fun DrawScope.devices(core: Offset, shown: Float) {
        if (shown <= 0) return
        val spots = scene.layout.devices.map { core + (screen(it) - core) * shown }
        spots.forEachIndexed { i, p ->
            if (i == 0) return@forEachIndexed
            if (scene.map.devices[i].inReach) {
                drawLine(Color.White.copy(alpha = 0.5f * shown), spots[0], p, strokeWidth = 1.1f * dp)
            } else {
                drawLine(Color.White.copy(alpha = 0.35f * shown), spots[0], p, strokeWidth = dp, cap = StrokeCap.Round,
                    pathEffect = PathEffect.dashPathEffect(floatArrayOf(dp, 5 * dp)))
            }
        }
        fun radius(i: Int) = (if (i == 0) RiverLayout.CORE_RADIUS else RiverLayout.DEVICE_RADIUS) * scale
        for (i in spots.indices.reversed()) {
            val device = scene.map.devices[i]
            val p = spots[i]
            val r = radius(i)
            val tint = if (device.inReach) Color.White else Color(0xFF9C9C9C)
            if (device.inReach) glow(p, r * 0.6f, r * 1.7f, tint, 0.3f * shown)
            drawCircle(SpaceBase, r, p, alpha = shown)
            drawCircle(tint.copy(alpha = 0.10f * shown), r, p)
            val isPicked = picked == RiverPick.Device(device.id)
            drawCircle(tint.copy(alpha = (if (device.inReach) 1f else 0.7f) * shown), r, p, style = Stroke((if (isPicked) 2.4f else 1.2f) * dp))
            icons.getOrNull(i)?.let { icon ->
                translate(p.x - r / 2, p.y - r / 2) { with(icon) { draw(Size(r, r), alpha = shown, colorFilter = ColorFilter.tint(tint)) } }
            }
            taken += Rect(p, r)
        }
        // Names come once they are in place.
        val named = RiverLayout.smooth(0.8f, 1f, shown)
        if (named <= 0) return
        spots.forEachIndexed { i, p ->
            val device = scene.map.devices[i]
            label(device.name, device.status, p.x, p.y + radius(i) + 3 * dp, 13f, limit = 50 * scale, opacity = named, shortens = true)
        }
        val more = scene.map.devices.size - spots.size
        if (more > 0) label("and $more more", null, core.x, core.y + 73 * scale, 12f, opacity = 0.7f * named)
    }

    private fun DrawScope.groups() {
        val spots = scene.layout.groups
        spots.forEachIndexed { i, spot ->
            val p = screen(spot.center)
            val r = spot.radius * scale
            if (!view.inflate(r).contains(p)) return@forEachIndexed
            val isPicked = picked == RiverPick.GroupRelay(scene.map.groupRelays[i].id)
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
            val relay = scene.map.groupRelays[i]
            label(relay.name, if (zoom > 1.9f) RiverMap.count(relay.groups.size, "group", "groups") else null,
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
            label(outlet.name, null, p.x, p.y + r + 5 * dp, 12f, must = isPicked, backing = 0.72f)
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
            val tint = if (source.messages && !source.reading) MessageColor else RingColor
            glow(p, 0f, r * 2.6f, tint, 0.4f * a)
            drawCircle(tint.copy(alpha = a), r, p)
            // Orange round a relay you post to as well: it is at both ends.
            if (source.postsHere || isPicked) {
                drawCircle((if (source.postsHere) GlobeAccent else tint).copy(alpha = a), r + 3 * dp, p, style = Stroke(1.4f * dp))
            }
        }
        // Every dot in sight, streaming or not: no name sits on one.
        val dots = sources.indices.mapNotNull { i ->
            screen(spots[i]).takeIf(view::contains)?.let { RiverLayout.Dot(it, RiverLayout.dotRadius(sources[i]) * grow) }
        }
        val page = Rect(0f, topBar, size.width, size.height)
        // Most used first, so they get the room.
        val zoom = scene.camera.zoom
        sources.forEachIndexed { i, source ->
            val isPicked = picked?.relay == source.id
            if (!source.flows && zoom <= 1.5f && !isPicked) return@forEachIndexed
            val p = screen(spots[i])
            if (!view.contains(p)) return@forEachIndexed
            val people = if (zoom > 1.9f && source.people.isNotEmpty()) RiverMap.count(source.people.size, "person", "people") else null
            // A stream leaves its relay downward, so its name goes above when it can.
            label(source.name, people, p.x, p.y, 12f, opacity = if (source.flows) 1f else 0.6f, backing = if (source.flows) 0.5f else 0f) {
                RiverLayout.namePlate(it, p, RiverLayout.dotRadius(source) * grow, dots, taken, page, under = !source.flows, dp = dp)
            }
        }
    }

    private fun DrawScope.measure(words: String, points: Float, weight: FontWeight, widest: Int = Constraints.Infinity): TextLayoutResult = text.measure(
        words,
        TextStyle(color = GlobeLabel, fontSize = points.sp, fontWeight = weight, shadow = Shadow(Color.Black, blurRadius = 4 * dp)),
        softWrap = false, maxLines = 1, overflow = TextOverflow.Ellipsis, constraints = Constraints(maxWidth = widest),
    )

    /**
     * A name, only where it covers nothing already drawn, moved a little to keep
     * it off the screen's edge. [y] is its top. [plate] finds the spot for its
     * size instead, dark plate included, or says there is none.
     */
    private fun DrawScope.label(
        words: String, detail: String?, at: Float, y: Float, points: Float, limit: Float = 170 * dp, opacity: Float = 1f,
        must: Boolean = false, shortens: Boolean = false, backing: Float = 0f,
        plate: ((Size) -> Rect?)? = null,
    ) {
        val widest = if (shortens) max(limit, 64 * dp).toInt() else Constraints.Infinity
        val name = measure(if (words.length > 26) words.take(25) + "…" else words, points, FontWeight.SemiBold, widest)
        if (name.size.width > max(limit, 64 * dp) && !must) return
        val under = detail?.let { measure(it, points - 2, FontWeight.Normal, widest) }
        val width = max(name.size.width, under?.size?.width ?: 0).toFloat()
        val height = (name.size.height + (under?.size?.height ?: 0)).toFloat()
        val room = max(size.width / 2, size.width - width / 2 - 3 * dp)
        val x = at + (at.coerceIn(size.width - room, room) - at).coerceIn(-14 * dp, 14 * dp)
        val spot = if (plate == null) null else plate(Size(width, height)) ?: return
        val frame = spot?.let { Rect(it.left + RiverLayout.PLATE_X * dp, it.top + RiverLayout.PLATE_Y * dp, it.right - RiverLayout.PLATE_X * dp, it.bottom - RiverLayout.PLATE_Y * dp) }
            ?: Rect(Offset(x - width / 2, y), Size(width, height))
        if (frame.top > size.height || (frame.top < topBar && !must)) return
        if (spot == null && !must && (frame.left <= 2 * dp || frame.right >= size.width - 2 * dp || taken.any { it.overlaps(frame) })) return
        taken += spot ?: frame
        // Over lines that run on past it.
        if (backing > 0) drawRoundRect(SpaceBase.copy(alpha = backing * opacity), Offset(frame.left - 5 * dp, frame.top - dp),
            Size(width + 10 * dp, height + 2 * dp), CornerRadius(6 * dp))
        drawText(name, topLeft = Offset(frame.center.x - name.size.width / 2f, frame.top), alpha = 0.95f * opacity)
        if (under != null) drawText(under, topLeft = Offset(frame.center.x - under.size.width / 2f, frame.top + name.size.height), alpha = 0.62f * opacity)
    }

    private companion object {
        const val UNIT_NAME = "My vault's relay\nand mesh devices"
    }
}
