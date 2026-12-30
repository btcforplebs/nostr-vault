package com.nostrvault.ui.screens.relayriver

import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

/**
 * Where everything on the river sits. The world is 874 high and as wide as the
 * screen's shape makes it, so a tablet fills its width. Each relay's and
 * person's spot comes from its key, like a star on the globe: the same relay
 * is in the same place every time, on every device. iOS `RiverLayout`.
 */
internal class RiverLayout(map: RiverMap, val width: Float) {
    /** One thin line of a relay's stream, always in the direction notes go. */
    class Strand(
        points: List<Offset>,
        /** Which source or outlet it belongs to. */
        val relay: Int,
        /** Its own beat, so neighbours don't sway as one. */
        val phase: Float,
        /** The point, besides both ends, that holds still (an outlet). */
        tied: Int? = null,
    ) {
        val size = points.size
        val xs = FloatArray(size) { points[it].x }
        val ys = FloatArray(size) { points[it].y }
        /** Distance along the line at each point. */
        val at = FloatArray(size)
        /** How freely each point sways, 0 to 1: still where the line is tied. */
        val loose: FloatArray
        /** People on it, as distances along it. */
        var people = FloatArray(0)
            private set
        /** Each of [people]'s spot before it sways, and how freely it does. */
        var peopleX = FloatArray(0)
            private set
        var peopleY = FloatArray(0)
            private set
        var peopleLoose = FloatArray(0)
            private set
        val length: Float get() = at[size - 1]

        init {
            for (i in 1 until size) at[i] = at[i - 1] + distance(points[i], points[i - 1])
            loose = FloatArray(size) { i ->
                var near = min(at[i], length - at[i])
                if (tied != null) near = min(near, abs(at[i] - at[tied]))
                min(1f, near / 70f)
            }
        }

        /** The stretch of line [distance] falls on. */
        fun segment(distance: Float): Int {
            var low = 0
            var high = size - 1
            while (high - low > 1) {
                val mid = (low + high) / 2
                if (at[mid] <= distance) low = mid else high = mid
            }
            return low
        }

        /** The point [distance] along the line, and how freely it sways. */
        inline fun <T> spot(distance: Float, use: (x: Float, y: Float, loose: Float) -> T): T {
            val i = segment(distance)
            val j = min(size - 1, i + 1)
            val t = ((distance - at[i]) / max(0.001f, at[j] - at[i])).coerceIn(0f, 1f)
            return use(xs[i] + (xs[j] - xs[i]) * t, ys[i] + (ys[j] - ys[i]) * t, loose[i] + (loose[j] - loose[i]) * t)
        }

        fun point(distance: Float): Offset = spot(distance) { x, y, _ -> Offset(x, y) }

        fun seat(distances: List<Float>) {
            people = distances.toFloatArray()
            peopleX = FloatArray(people.size)
            peopleY = FloatArray(people.size)
            peopleLoose = FloatArray(people.size)
            for (i in people.indices) spot(people[i]) { x, y, l -> peopleX[i] = x; peopleY[i] = y; peopleLoose[i] = l }
        }
    }

    /** A group's circle, and its people going round inside it. */
    class Circle(val center: Offset, val radius: Float, members: List<String>) {
        val people = min(MAX_CROWD, members.size)
        /** How far out each one goes, as a part of the radius. */
        val reach = FloatArray(people)
        /** Where on its round each one starts. */
        val turn = FloatArray(people)

        init {
            for (n in 0 until people) {
                val random = Seeded(members[n])
                reach[n] = 0.36f + 0.22f * (n % 3) + random.next(-0.05, 0.05)
                turn[n] = random.next(0.0, 2 * PI)
            }
        }
    }

    val core = Offset(width / 2, CORE_Y)
    /** None until the first read is in: one spot for each device, never more. This phone first. */
    val devices: List<Offset> = if (map.devices.isEmpty()) emptyList() else {
        listOf(core) + AROUND.take(map.devices.size - 1).map { core + it }
    }
    val groups: List<Circle> = placeGroups(map.groups)
    val sources: List<Offset>
    val outlets: List<Offset>
    val inflow: List<Strand>
    val outflow: List<Strand>

    init {
        sources = placeSources(map.sources)
        outlets = placeOutlets(map.outlets.size)
        inflow = runIn(map.sources)
        outflow = runOut(map.outlets)
    }

    /** The area the groups on one side fill: what a zoom into it shows. */
    fun side(left: Boolean): Rect {
        val inner = 94f
        val outer = min(width / 2 - 10, 620f)
        val x = if (left) core.x - outer else core.x + inner
        return Rect(Offset(x, 348f), Size(outer - inner, 180f))
    }

    /** Groups alternate left and right, so both sides always fill evenly. */
    private fun placeGroups(list: List<RiverMap.Group>): List<Circle> {
        val shown = min(list.size, MAX_GROUPS_PER_SIDE * 2)
        // Both sides use the fuller one's grid, so every circle is one size.
        val most = (shown + 1) / 2
        val left = cells(most, most, side(left = true), towardRight = true)
        val right = cells(shown / 2, most, side(left = false), towardRight = false)
        return (0 until shown).map {
            val (center, radius) = if (it % 2 == 0) left[it / 2] else right[it / 2]
            Circle(center, radius, list[it].members.orEmpty())
        }
    }

    // The top

    /** The river's own bend, left and right down the middle. */
    private fun bend(y: Float): Float = core.x + 24 * sin((y - 345) / 78) * smooth(0f, 90f, abs(y - 345))

    private fun placeSources(list: List<RiverMap.Source>): List<Offset> {
        val out = ArrayList<Offset>(list.size)
        list.forEachIndexed { i, source ->
            val random = Seeded(source.id)
            // The relays worth a name keep clear of the edges and the top bar.
            val named = i < 10
            val edge = if (named) 58.0 else -24.0
            val top = if (named) 132.0 else -60.0
            val bottom = if (named) 300.0 else 306.0
            var best = Offset(width / 2, 0f)
            var far = -1f
            repeat(14) {
                val p = Offset(random.next(edge, width - edge), random.next(top, bottom))
                if (p.y > 70 && abs(p.x - bend(p.y)) < (if (named) 52 else 26) + max(0f, p.y - 120) * 0.12f) return@repeat
                val clear = out.minOfOrNull { distance(it, p) } ?: 1000f
                if (clear > far) { far = clear; best = p }
            }
            out += best
        }
        return out
    }

    private fun runIn(list: List<RiverMap.Source>): List<Strand> {
        val out = ArrayList<Strand>()
        for (side in floatArrayOf(-1f, 1f)) {
            // Whoever joins later joins on the outside, so no two cross.
            val joins = list.indices
                .filter { list[it].flows && (sources[it].x < bend(max(60f, sources[it].y))) == (side < 0) }
                .map { it to min(338f, max(120f, sources[it].y + 46 + abs(sources[it].x - core.x) * 0.2f)) }
                .sortedWith(compareBy({ it.second }, { it.first }))
            val counts = joins.map { min(6, 2 + list[it.first].people.size / 14) }
            // The trunk stays between the devices beside it, however many run.
            val step = min(0.62f, 27f / max(1, counts.sum()))
            var lane = 0.3f
            joins.forEachIndexed { n, (relay, joinY) ->
                val random = Seeded(list[relay].id + "in")
                val strands = ArrayList<Strand>()
                repeat(counts[n]) {
                    lane += step
                    val off = lane * side
                    val p = curve(sources[relay], Offset(bend(joinY) + off, joinY))
                    var y = joinY + 8
                    while (y < 345) { p += Offset(bend(y) + off, y); y += 8 }
                    if (lane < 13) {
                        // The middle of the river runs straight down into you.
                        p.join(Offset(core.x + off * 0.8f, core.y - 14), 14)
                    } else {
                        // The rest pass the devices above and come in beside you.
                        p.join(Offset(core.x + side * (22 + lane * 0.62f), core.y - 26), 22)
                        p.join(Offset(core.x + side * 14, core.y + random.next(-4.0, 12.0)), 18)
                    }
                    strands += Strand(p, relay, phase = random.next(0.0, 6.28))
                }
                seat(list[relay].people, strands)
                out += strands
            }
        }
        return out
    }

    // The bottom

    private fun placeOutlets(count: Int): List<Offset> {
        if (count == 0) return emptyList()
        val columns = max(1, min(count, ((width - 40) / 112).toInt()))
        val rows = (count + columns - 1) / columns
        val top = if (rows == 1) 650f else 606f
        val gap = if (rows == 1) 0f else min(52f, 104f / (rows - 1))
        return (0 until count).map { i ->
            val row = i / columns
            val column = i % columns
            val inRow = min(columns, count - row * columns)
            val spread = min(width - 120, (inRow - 1) * 220f)
            val t = if (inRow == 1) 0f else column.toFloat() / (inRow - 1) - 0.5f
            // Neighbours sit a little higher and lower, so names have room.
            val dip = if (column % 2 == 0) 0f else if (rows == 1) 34f else 12f
            val nudge = if (inRow == 1 && row > 0) 40f else 0f
            Offset(core.x + t * spread + nudge, top + row * gap + dip)
        }
    }

    private fun runOut(list: List<RiverMap.Outlet>): List<Strand> {
        val out = ArrayList<Strand>()
        list.forEachIndexed { i, outlet ->
            val random = Seeded(outlet.id + "out")
            val end = outlets[i]
            val lane = (i - (list.size - 1) / 2f) * min(9f, 34f / max(1, list.size))
            val strands = ArrayList<Strand>()
            val starts = ArrayList<Float>()
            for (k in 0 until 7) {
                val l = (k - 3) / 3f
                val meet = Offset(core.x + lane + l * 3.5f, 556f)
                val p: MutableList<Offset>
                if (abs(l) < 0.4f) {
                    p = curve(Offset(core.x + l * 12, core.y + 12), meet, 16)
                } else {
                    // Around the outside of the devices below, and back in.
                    val side = if (l < 0) -1f else 1f
                    val x = core.x + side * (84 + abs(l) * 5 + lane * 0.12f)
                    p = curve(Offset(core.x + side * 14, core.y + 6), Offset(x, 478f), 20)
                    p.join(Offset(x, 498f), 8)
                    p.join(meet, 26)
                }
                p.join(Offset(end.x + l * 3, end.y), 28)
                val start = p.size - 1
                p.join(Offset(end.x + l * 44 + (end.x - core.x) * 0.2f, 930f), 14)
                val strand = Strand(p, i, phase = random.next(0.0, 6.28), tied = start)
                strands += strand
                starts += strand.at[start]
            }
            // Your readers are past the relay, where your posts go on to.
            seat(outlet.people, strands, starts)
            out += strands
        }
        return out
    }

    /** Each person's dot, spread over a relay's lines by their key. */
    private fun seat(people: List<String>, strands: List<Strand>, from: List<Float>? = null) {
        if (strands.isEmpty()) return
        val seats = List(strands.size) { ArrayList<Float>() }
        for (person in people.take(MAX_PEOPLE)) {
            val random = Seeded(person)
            val k = min(strands.size - 1, (random.next(0.0, 1.0) * strands.size).toInt())
            seats[k] += random.next((from?.get(k) ?: 0f).toDouble(), strands[k].length.toDouble())
        }
        strands.forEachIndexed { k, strand -> strand.seat(seats[k]) }
    }

    /**
     * The same numbers for the same key on every launch and device: FNV-1a into
     * splitmix64, the same steps as iOS.
     */
    class Seeded(key: String) {
        private var state = key.toByteArray().fold(-3750763034362895579L) { h, b -> (h xor (b.toLong() and 0xff)) * 1_099_511_628_211L }

        fun unit(): Double {
            state += -7046029254386353131L
            var z = state
            z = (z xor (z ushr 30)) * -4658895280553007687L
            z = (z xor (z ushr 27)) * -7723592293110705685L
            z = z xor (z ushr 31)
            return (z ushr 40).toDouble() / (1 shl 24)
        }

        fun next(from: Double, to: Double): Float = (from + (to - from) * unit()).toFloat()
    }

    companion object {
        const val HEIGHT = 874f
        const val CORE_Y = 437f
        const val CORE_RADIUS = 20f
        const val DEVICE_RADIUS = 16f
        /** Paired devices drawn around this phone. */
        const val MAX_DEVICES = 6
        const val MAX_GROUPS_PER_SIDE = 24
        /** People drawn on one relay's streams. */
        const val MAX_PEOPLE = 90
        /** People drawn in one group's circle. */
        const val MAX_CROWD = 120
        /** The narrowest world: a phone's. */
        const val MIN_WIDTH = 402f

        private val AROUND = listOf(Offset(-58f, -50f), Offset(58f, 50f), Offset(58f, -50f), Offset(-58f, 50f),
            Offset(-72f, 0f), Offset(72f, 0f))

        fun worldWidth(size: Size): Float =
            if (size.height <= 0) MIN_WIDTH else (HEIGHT * size.width / size.height).coerceIn(MIN_WIDTH, 1700f)

        /** [count] circles in the roomiest grid that would fit [most] of them in [area], against the edge nearest the devices. */
        fun cells(count: Int, most: Int, area: Rect, towardRight: Boolean): List<Pair<Offset, Float>> {
            if (count <= 0) return emptyList()
            var columns = 1
            var cell = 0f
            for (c in 1..most) {
                val fits = minOf(area.width / c, area.height / ((most + c - 1) / c), 96f)
                if (fits > cell + 0.01f) { columns = c; cell = fits }
            }
            val rows = (most + columns - 1) / columns
            // A row is a circle and the name under it.
            val high = min(area.height / rows, 104f)
            return (0 until count).map { i ->
                val column = i / rows
                val inColumn = min(rows, count - column * rows)
                val x = (column + 0.5f) * cell
                Offset(if (towardRight) area.right - x else area.left + x,
                    area.center.y + (i % rows - (inColumn - 1) / 2f) * high) to cell * 0.27f
            }
        }

        fun distance(a: Offset, b: Offset): Float = hypot(a.x - b.x, a.y - b.y)
        fun mix(a: Offset, b: Offset, t: Float): Offset = Offset(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t)
        fun smooth(a: Float, b: Float, x: Float): Float {
            val t = ((x - a) / (b - a)).coerceIn(0f, 1f)
            return t * t * (3 - 2 * t)
        }

        /** Leaves [a] and reaches [b] heading straight down. */
        fun curve(a: Offset, b: Offset, steps: Int = 22): MutableList<Offset> {
            val h = (b.y - a.y) * 0.55f
            val c = Offset(a.x, a.y + h)
            val d = Offset(b.x, b.y - h)
            return MutableList(steps + 1) { i ->
                val t = i.toFloat() / steps
                val q = mix(c, d, t)
                mix(mix(mix(a, c, t), q, t), mix(q, mix(d, b, t), t), t)
            }
        }

        /** Carries the line on to [b]. */
        private fun MutableList<Offset>.join(b: Offset, steps: Int) {
            addAll(curve(last(), b, steps).drop(1))
        }
    }
}
