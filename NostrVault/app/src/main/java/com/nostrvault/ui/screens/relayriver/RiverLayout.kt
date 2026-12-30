package com.nostrvault.ui.screens.relayriver

import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * Where everything on the river sits. The world is 874 high and as wide as the
 * screen's shape makes it, so a tablet fills its width. Each relay's and
 * person's spot comes from its key, like a star on the globe: the same relay
 * is in the same place every time, on every device. iOS `RiverLayout`.
 */
internal class RiverLayout(
    map: RiverMap,
    val width: Float,
    /** Where relays already are, by id. They stay there while more lists come in and the order changes. */
    seats: Map<String, Offset> = emptyMap(),
) {
    /** A relay's dot, its ring included. */
    data class Dot(val center: Offset, val radius: Float)

    /** One thin line of a relay's stream, always in the direction notes go. */
    class Strand(
        points: List<Offset>,
        /** Which source or outlet it belongs to. */
        val relay: Int,
        /** Its own beat, so neighbours don't sway as one. */
        val phase: Float,
        /** The point, besides both ends, that holds still (an outlet). */
        tied: Int? = null,
        /** The account's messages come in on it, not the notes it reads. */
        val messages: Boolean = false,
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

    /** A group relay's circle, and the people in your groups there, going round inside it. */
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
    /**
     * Where each device sits inside the opened middle, this phone first. None
     * until the first read is in, and never more spots than devices.
     */
    val devices: List<Offset> = seats(min(map.devices.size, MAX_DEVICES + 1)).map { core + it }
    val groups: List<Circle> = placeGroups(map.groupRelays)
    val sources: List<Offset>
    val outlets: List<Offset>
    val inflow: List<Strand>
    val outflow: List<Strand>

    init {
        sources = placeSources(map.sources, seats)
        outlets = placeOutlets(map.outlets.size)
        inflow = runIn(map.sources)
        outflow = runOut(map.outlets)
    }

    /** The area the group relays on one side fill: what a zoom into it shows. */
    fun side(left: Boolean): Rect {
        val inner = 94f
        val outer = min(width / 2 - 10, 620f)
        val x = if (left) core.x - outer else core.x + inner
        return Rect(Offset(x, 348f), Size(outer - inner, 180f))
    }

    /** Group relays alternate left and right, so both sides always fill evenly. */
    private fun placeGroups(list: List<RiverMap.GroupRelay>): List<Circle> {
        val shown = min(list.size, MAX_GROUPS_PER_SIDE * 2)
        // Both sides use the fuller one's grid, so every circle is one size.
        val most = (shown + 1) / 2
        val left = cells(most, most, side(left = true), towardRight = true)
        val right = cells(shown / 2, most, side(left = false), towardRight = false)
        return (0 until shown).map {
            val (center, radius) = if (it % 2 == 0) left[it / 2] else right[it / 2]
            Circle(center, radius, list[it].people)
        }
    }

    // The top

    private fun placeSources(list: List<RiverMap.Source>, seats: Map<String, Offset>): List<Offset> {
        val out = ArrayList<Offset>(list.size)
        // Streaming relays come first and take the room they need.
        val flowing = list.indexOfFirst { !it.flows }.let { if (it < 0) list.size else it }
        val taken = list.take(flowing).mapNotNullTo(ArrayList()) { source -> seats[source.id]?.let { Dot(it, MOST_RADIUS) } }
        // Where the names go at first sight. No later dot sits on one.
        val plates = ArrayList<Rect>()
        val page = Rect(0f, PAGE_TOP, width, HEIGHT)
        fun covers(p: Offset): Boolean =
            plates.any { touches(it, p, MOST_RADIUS) } || (0 until min(flowing, out.size)).any { distance(out[it], p) < 16 }
        list.forEachIndexed { i, source ->
            if (i == flowing) list.drop(flowing).mapNotNullTo(taken) { faint ->
                seats[faint.id]?.takeUnless(::covers)?.let { Dot(it, MOST_RADIUS) }
            }
            val radius = dotRadius(source)
            fun plate(p: Offset): Rect? = namePlate(nameSize(source.name), p, radius, taken, plates, page)
            // A faint one steps aside when a stream's name needs its place.
            val seat = seats[source.id]
            if (seat != null && (source.flows || !covers(seat))) {
                out += seat
                if (source.flows) plate(seat)?.let { plates += it }
                return@forEachIndexed
            }
            val random = Seeded(source.id)
            // The relays worth a name keep clear of the edges and the top bar.
            val named = i < 10
            val edge = if (named) 58.0 else -24.0
            val top = if (named) 132.0 else -60.0
            val bottom = if (named) 300.0 else 306.0
            var best = Offset(width / 2, 0f)
            var far = -1f
            var own: Rect? = null
            repeat(40) {
                val p = Offset(random.next(edge, width - edge), random.next(top, bottom))
                if (p.y > 70 && abs(p.x - core.x) < (if (named) 52 else 26) + max(0f, p.y - 120) * 0.12f) return@repeat
                var clear = taken.minOfOrNull { distance(it.center, p) } ?: 1000f
                // Room for its name comes first, then room from the others.
                val room = if (source.flows) plate(p) else null
                if (covers(p)) clear *= 0.001f else if (source.flows && room == null) clear *= 0.01f
                if (clear > far) { far = clear; best = p; own = room }
            }
            out += best
            taken += Dot(best, MOST_RADIUS)
            own?.let { plates += it }
        }
        return out
    }

    /**
     * Every stream joins one straight trunk down the middle, evenly spread over
     * the middle shape's top edge.
     */
    private fun runIn(list: List<RiverMap.Source>): List<Strand> {
        class Join(val relay: Int, val y: Float, val left: Boolean) {
            /** Lines for the notes read there, then for the messages. */
            val reading = if (list[relay].reading) min(6, 2 + list[relay].people.size / 14) else 0
            val strands = reading + if (list[relay].messages) MESSAGE_LINES else 0
        }
        val joins = list.indices.filter { list[it].flows }.map {
            Join(it, min(338f, max(120f, sources[it].y + 46 + abs(sources[it].x - core.x) * 0.2f)), left = sources[it].x < core.x)
        }.sortedWith(compareBy({ it.y }, { it.relay }))
        // Left to right. Whoever joins later joins on the outside, so no two cross.
        val order = joins.filter { it.left }.reversed() + joins.filterNot { it.left }
        val lanes = lanes(order.sumOf { it.strands }, 1.1f)
        val out = ArrayList<Strand>()
        for (join in order) {
            val random = Seeded(list[join.relay].id + "in")
            val strands = List(join.strands) { k ->
                val x = core.x + lanes[out.size + k]
                // The message lines are the outer ones, on either side.
                val isMessages = (if (join.left) join.strands - 1 - k else k) >= join.reading
                val p = curve(sources[join.relay], Offset(x, join.y))
                if (isMessages && join.reading > 0) apart(p, if (join.left) -1f else 1f)
                var y = join.y + 8
                while (y < core.y - UNIT_EDGE) { p += Offset(x, y); y += 8 }
                p += Offset(x, core.y - UNIT_EDGE + UNDER)
                Strand(p, join.relay, phase = random.next(0.0, 6.28), messages = isMessages)
            }
            // The follows post there: they are on the lines you read.
            seat(list[join.relay].people, strands.filterNot { it.messages })
            out += strands
        }
        return out
    }

    /**
     * Bends message lines away from the read lines of the same relay on the way
     * over, so both colors show. Both ends stay where they are.
     */
    private fun apart(line: MutableList<Offset>, side: Float) {
        for (i in line.indices) {
            val bend = kotlin.math.sin(Math.PI.toFloat() * i / (line.size - 1))
            line[i] += Offset(side * 7 * bend, 7 * bend)
        }
    }

    // The bottom

    /**
     * Always mirrored about the middle. One row while there is room for the
     * names; past that up to three, no relay straight under another, so no
     * stream runs through a relay on its way to the next.
     */
    private fun placeOutlets(count: Int): List<Offset> {
        val columns = max(1, ((width - 40) / 112).toInt())
        val half = (width - 120) / 2
        if (count <= columns) {
            val pitch = min(220f, 2 * half / max(1, count - 1))
            return (0 until count).map {
                // Close neighbours sit a little higher and lower, so names have room.
                Offset(core.x + (it - (count - 1) / 2f) * pitch, if (min(it, count - 1 - it) % 2 == 1 && pitch < 150) 684f else 650f)
            }
        }
        val spots = when {
            columns == 3 && count in OUT_SPOTS -> OUT_SPOTS.getValue(count)
            // Evenly across, stepping down from both sides.
            else -> List(count) { (2f * it / (count - 1) - 1) to min(it, count - 1 - it) % 3 }
        }
        val deep = spots.maxOf { it.second }
        return spots.map { (across, row) -> Offset(core.x + across * half, if (deep == 1) 606f + 52 * row else 596f + 50 * row) }
    }

    /** Every stream leaves the middle shape's bottom edge straight down, and fans out to its relay. */
    private fun runOut(list: List<RiverMap.Outlet>): List<Strand> {
        val out = ArrayList<Strand>()
        // Left to right, so no two cross on the way.
        val order = list.indices.sortedWith(compareBy({ outlets[it].x }, { outlets[it].y }))
        val lanes = lanes(list.size * OUT_STRANDS, 1.6f)
        for (i in order) {
            val random = Seeded(list[i].id + "out")
            val end = outlets[i]
            val starts = ArrayList<Float>()
            val strands = List(OUT_STRANDS) { k ->
                val l = (k - (OUT_STRANDS - 1) / 2f) / ((OUT_STRANDS - 1) / 2f)
                val x = core.x + lanes[out.size + k]
                val p = mutableListOf(Offset(x, core.y + UNIT_EDGE - UNDER), Offset(x, core.y + UNIT_EDGE))
                p.join(Offset(end.x + l * 3, end.y), 30)
                val start = p.size - 1
                p.join(Offset(end.x + l * 44 + (end.x - core.x) * 0.2f, 930f), 14)
                Strand(p, i, phase = random.next(0.0, 6.28), tied = start).also { starts += it.at[start] }
            }
            // Your readers are past the relay, where your posts go on to.
            seat(list[i].people, strands, starts)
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
        /** The middle: one ten-sided shape, and how big it gets opened to show the devices. */
        const val UNIT_RADIUS = 64f
        const val UNIT_OPEN_RADIUS = 90f
        const val UNIT_SIDES = 10
        /** From its centre to its flat top and bottom edges, where the streams meet it. */
        val UNIT_EDGE = edge(UNIT_RADIUS)
        /** How far the streams run on under it, so none ends short of its edge. */
        private const val UNDER = 8f
        /** Half the width of the streams at its edge: a little less than the edge. */
        private const val TRUNK = 17f
        /** Lines to each relay you post to. */
        private const val OUT_STRANDS = 7
        /** Message lines from each relay the account's messages arrive on. */
        const val MESSAGE_LINES = 3
        const val CORE_RADIUS = 12f
        const val DEVICE_RADIUS = 9.5f
        /** Paired devices drawn with this phone. */
        const val MAX_DEVICES = 6
        const val MAX_GROUPS_PER_SIDE = 24
        /** People drawn on one relay's streams. */
        const val MAX_PEOPLE = 90
        /** People drawn in one group relay's circle. */
        const val MAX_CROWD = 120
        /** The narrowest world: a phone's. */
        const val MIN_WIDTH = 402f

        // Incoming names

        /** Under the menu, at first sight. */
        const val PAGE_TOP = 122f
        /** The biggest a dot gets, for the ones still filling with people. */
        private const val MOST_RADIUS = 9.7f

        /** How far a relay's dot reaches at first sight, its ring included. */
        fun dotRadius(source: RiverMap.Source): Float =
            1.5f + min(4.5f, sqrt(source.people.size.toFloat()) * 0.42f) + if (source.flows) 3.7f else 0f

        /** Room for a name before it is measured, a little generous. */
        fun nameSize(name: String): Size = Size(min(name.length, 26) * 6.6f, 15f)

        /**
         * Where a relay's name goes, its dark plate included: above its dot,
         * then beside it on the outer side, the inner side, then under it
         * ([under]: under it first). The first spot on the page that touches no
         * dot, its own included, and no other name. Null when there is none:
         * the name waits for a closer look. [dp]: how big a point is here.
         */
        fun namePlate(
            text: Size, at: Offset, radius: Float, dots: List<Dot>, names: List<Rect>, page: Rect,
            under: Boolean = false, dp: Float = 1f,
        ): Rect? {
            val w = text.width + 2 * PLATE_X * dp
            val h = text.height + 2 * PLATE_Y * dp
            val gap = radius + 2 * dp
            // At the edge, a name above or under moves in rather than going missing.
            val x = max(page.left + 2 * dp, min(at.x - w / 2, page.right - w - 2 * dp))
            val above = Offset(x, at.y - gap - h)
            val below = Offset(x, at.y + gap)
            val left = Offset(at.x - gap - w, at.y - h / 2)
            val right = Offset(at.x + gap, at.y - h / 2)
            val spots = if (at.x < page.center.x) listOf(above, left, right, below) else listOf(above, right, left, below)
            return (if (under) listOf(below) + spots else spots).firstNotNullOfOrNull { spot ->
                Rect(spot, Size(w, h)).takeIf { box ->
                    box.left >= page.left && box.right <= page.right && box.top >= page.top && box.bottom <= page.bottom &&
                        !touches(box, at, radius) && names.none(box::overlaps) && dots.none { touches(box, it.center, it.radius) }
                }
            }
        }

        /** How far a name's dark plate reaches past its letters, in points. */
        const val PLATE_X = 5f
        const val PLATE_Y = 2f

        fun touches(box: Rect, dot: Offset, radius: Float): Boolean =
            hypot(maxOf(box.left - dot.x, 0f, dot.x - box.right), maxOf(box.top - dot.y, 0f, dot.y - box.bottom)) < radius

        /** A corner of the middle shape, from its centre. The top and bottom are flat. */
        fun corner(i: Int, radius: Float): Offset {
            val turn = i * 2 * PI.toFloat() / UNIT_SIDES
            return Offset(cos(turn) * radius, sin(turn) * radius)
        }

        /** From the middle shape's centre to the middle of a side. */
        fun edge(radius: Float): Float = radius * cos(PI.toFloat() / UNIT_SIDES)

        /** This phone in the middle and the rest evenly round it; two sit side by side. */
        fun seats(count: Int): List<Offset> = when (count) {
            0 -> emptyList()
            1 -> listOf(Offset.Zero)
            2 -> listOf(Offset(-28f, 0f), Offset(28f, 0f))
            else -> {
                val around = count - 1
                // Level with the phone, or its flat side up, so left and right always match.
                val first = when (around) { 2, 6 -> 0.0; 4 -> -PI / 4; else -> -PI / 2 }
                listOf(Offset.Zero) + (0 until around).map {
                    val turn = first + it * 2 * PI / around
                    Offset((cos(turn) * 52).toFloat(), (sin(turn) * 50).toFloat())
                }
            }
        }

        /** On a phone, where every name still fits: how far across from the middle, and which row. */
        private val OUT_SPOTS: Map<Int, List<Pair<Float, Int>>> = run {
            fun pair(x: Float, row: Int) = listOf(-x to row, x to row)
            val four = pair(1f, 0) + pair(0.5f, 1)
            val six = pair(1f, 0) + pair(0.75f, 1) + pair(0.46f, 2)
            mapOf(4 to four, 5 to four + (0f to 0), 6 to six, 7 to six + (0f to 0))
        }

        /** [count] lines side by side about the middle, [gap] apart or closer when there are many. */
        private fun lanes(count: Int, gap: Float): FloatArray {
            val step = min(gap, 2 * TRUNK / max(1, count - 1))
            return FloatArray(count) { (it - (count - 1) / 2f) * step }
        }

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
