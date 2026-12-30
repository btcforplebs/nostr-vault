package com.nostrvault.ui.screens.relayriver

import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import com.nostrvault.data.model.GlobeCamera
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min

/**
 * The river's moving parts: its camera, the notes on their way in, and what
 * the frame clock needs to know to sleep like the globe's when nothing moves.
 * Main thread only. iOS `RiverScene`.
 */
@Stable
internal class RiverScene(private val clock: () -> Double = { System.nanoTime() / 1e9 }) {
    /** One real note on its way in from the relay that sent it. */
    class Flight(val strand: RiverLayout.Strand, val born: Double)

    /** The clock runs. It stops [GlobeCamera.SLEEP_AFTER] after the last touch or note. */
    var awake by mutableStateOf(true)
        private set
    /** What is in the middle of the screen, for the menu's title. */
    var place by mutableStateOf(RiverPlace.ALL)
        private set
    /** Goes up with every frame: what the drawing reads to know it must draw again. */
    var frame by mutableLongStateOf(0L)
        private set

    /** The middle is opened up and shows the devices. */
    var open by mutableStateOf(false)
        private set
    /** How far it has opened, 0 to 1. */
    var opened = 0f
        private set

    val camera = RiverCamera()
    var map = RiverMap()
        private set
    var layout = RiverLayout(map, RiverLayout.MIN_WIDTH)
        private set
    var flights: List<Flight> = emptyList()
        private set
    /** How far the current has run: it stops, and carries on from there. */
    var current = 0.0
        private set
    var now = 0.0
        private set
    var reduceMotion = false
        set(value) {
            field = value
            if (value) dropNotes()
            touch()
        }
    /** A finger is on it. */
    var touching = false
    /** Under a finger or on the way somewhere: every frame the screen has. */
    val quick: Boolean get() = touching || camera.flying || turning

    /** The middle is on its way open or closed. */
    private val turning: Boolean get() = opened != if (open) 1f else 0f
    /** The middle shape's size now, in the world's points. */
    val unitRadius: Float get() = RiverLayout.UNIT_RADIUS + (RiverLayout.UNIT_OPEN_RADIUS - RiverLayout.UNIT_RADIUS) * opened

    private var strands: Map<String, List<RiverLayout.Strand>> = emptyMap()
    private val waiting = ArrayDeque<RiverLayout.Strand>()
    private var lastTick: Double? = null
    private var lastTouch = clock()
    private var nextStrand = 0
    private var released = 0.0

    fun load(map: RiverMap, width: Float) {
        if (map == this.map && width == layout.width) return
        // Devices and group relays coming and going must not drop the relays' notes.
        val keeps = map.sources == this.map.sources && width == layout.width
        if (width != layout.width) camera.center += Offset((width - layout.width) / 2, 0f)
        // No relay moves while more lists load.
        val seats = if (width == layout.width) this.map.sources.map { it.id }.zip(layout.sources).toMap() else emptyMap()
        this.map = map
        layout = RiverLayout(map, width, seats)
        if (!keeps) {
            dropNotes()
            // What it hears is the feed's, so no note rides a message line.
            strands = layout.inflow.filterNot { it.messages }.groupBy { map.sources[it.relay].id }
        }
        frame++
        touch()
    }

    /** Notes that just came in, by relay. */
    fun arrive(counts: Map<String, Int>) {
        if (reduceMotion) return
        for ((relay, count) in counts) {
            val lines = strands[relay] ?: continue
            repeat(min(count, MAX_WAITING - waiting.size)) { waiting += lines[nextStrand++ % lines.size] }
        }
        if (waiting.isNotEmpty()) wake()
    }

    fun touch() {
        lastTouch = clock()
        wake()
    }

    private fun wake() {
        if (awake) return
        lastTick = null
        awake = true
    }

    /** The clock starts again: the time it stood still doesn't count. */
    fun resume() { lastTick = null }

    fun dropNotes() {
        flights = emptyList()
        waiting.clear()
    }

    /** Goes to a part of the river. The middle opens when it is that part, and closes when it isn't. */
    fun fly(to: RiverPlace, size: Size) {
        val target = to.target(layout, size) ?: return
        turn(open = to == RiverPlace.DEVICES)
        camera.fly(target.center, target.zoom, animated = !reduceMotion)
        touch()
    }

    fun close() = turn(open = false)

    private fun turn(open: Boolean) {
        this.open = open
        if (reduceMotion) opened = if (open) 1f else 0f
        touch()
    }

    private fun stepOpening(dt: Double) {
        // Zoomed back out, there is no room for them: one shape again.
        if (open && camera.heading.zoom < RiverPlace.OPEN_ABOVE) open = false
        val goal = if (open) 1f else 0f
        if (opened == goal) return
        opened += (goal - opened) * (1 - exp(-dt.toFloat() * 7f))
        if (reduceMotion || kotlin.math.abs(goal - opened) < 0.004f) opened = goal
    }

    fun tick(now: Double) {
        val dt = lastTick?.let { (now - it).coerceIn(0.0, 0.05) } ?: 0.0
        lastTick = now
        this.now = now
        camera.step(dt)
        stepOpening(dt)
        val busy = flights.isNotEmpty() || waiting.isNotEmpty()
        val flows = !reduceMotion && (busy || now - lastTouch <= GlobeCamera.SLEEP_AFTER)
        if (flows) current += dt
        if (flights.isNotEmpty()) flights = flights.filter { (now - it.born) * SPEED <= it.strand.length }
        if (waiting.isNotEmpty() && flights.size < MAX_FLIGHTS && now - released >= 1 / PER_SECOND) {
            released = now
            flights = flights + Flight(waiting.removeFirst(), now)
        }
        place = RiverPlace.at(camera, layout)
        if (!flows && !touching && now - lastTouch > 0.6 && !camera.flying && !turning) awake = false
        frame++
    }

    /** What a tap lands on, within a fingertip. */
    fun hit(point: Offset, size: Size, dp: Float): RiverPick? {
        val scale = camera.scale(size)
        fun nearest(points: List<Offset>, reach: (Int) -> Float): Int? = points.indices
            .map { it to RiverLayout.distance(camera.screen(points[it], size), point) }
            .filter { (i, gap) -> gap < reach(i) }
            .minByOrNull { it.second }?.first
        if (onUnit(point, size)) {
            if (!open) return RiverPick.Unit
            return nearest(layout.devices) { max(24 * dp, RiverLayout.CORE_RADIUS * scale) }?.let { RiverPick.Device(map.devices[it].id) }
        }
        nearest(layout.groups.map { it.center }) { max(22 * dp, layout.groups[it].radius * scale) }
            ?.let { return RiverPick.GroupRelay(map.groupRelays[it].id) }
        nearest(layout.outlets) { 28 * dp }?.let { return RiverPick.Outlet(map.outlets[it].id) }
        // A relay with a stream wins over a faint one beside it.
        val flowing = map.sources.count { it.flows }
        val source = nearest(layout.sources.take(flowing)) { 26 * dp } ?: nearest(layout.sources) { 18 * dp }
        return source?.let { RiverPick.Source(map.sources[it].id) }
    }

    /** On the middle shape, whatever size it is now. */
    fun onUnit(point: Offset, size: Size): Boolean =
        layout.devices.isNotEmpty() && RiverLayout.distance(camera.world(point, size), layout.core) < unitRadius

    companion object {
        /** A note's points a second, in the world's own points. */
        const val SPEED = 95.0
        /**
         * Notes on the river at once, and how many set out a second: a feed
         * opening brings hundreds together. The rest are not drawn.
         */
        const val MAX_FLIGHTS = 160
        const val PER_SECOND = 30.0
        const val MAX_WAITING = 60
    }
}
