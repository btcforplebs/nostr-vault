package com.nostrvault.ui.screens.relayriver

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.PhoneAndroid
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import com.nostrvault.data.model.groups.GroupList10009
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.service.groups.GroupRelayRows
import com.nostrvault.service.groups.RelayPageStore
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The relay river: what it shows, where it sits and how it is looked at. iOS `RelayRiverTests`. */
class RelayRiverTest {
    private fun map(
        lists: RiverMap.Lists = RiverMap.Lists(), follows: List<String> = emptyList(), posts: Map<String, List<String>> = emptyMap(),
        reads: Map<String, List<String>> = emptyMap(), groups: Int = 0, devices: Int = 1,
    ): RiverMap {
        val ends = RiverMap.ends(lists, follows, posts, reads)
        return RiverMap(
            ends.sources, ends.outlets,
            (0 until groups).map { RiverMap.GroupRelay("g$it", "Relay $it", "groups.example.com", emptyList(), emptyList()) },
            (0 until devices).map { RiverMap.Device("d$it", "D$it", Icons.Filled.PhoneAndroid, "", true) },
            ends.known,
        )
    }

    // Real data only

    @Test fun `nothing known draws nothing`() {
        val empty = map(devices = 0)
        assertTrue(empty.sources.isEmpty() && empty.outlets.isEmpty())
        val layout = RiverLayout(empty, 402f)
        assertTrue(layout.inflow.isEmpty() && layout.outflow.isEmpty() && layout.devices.isEmpty())
    }

    @Test fun `every spot has something behind it`() {
        for ((groups, devices) in listOf(0 to 1, 3 to 2, 60 to 9)) {
            val m = map(RiverMap.Lists(read = listOf("wss://a.example.com"), write = listOf("wss://b.example.com")), groups = groups, devices = devices)
            val layout = RiverLayout(m, 402f)
            assertTrue(layout.devices.size <= m.devices.size && layout.devices.size <= RiverLayout.MAX_DEVICES + 1)
            assertTrue(layout.groups.size <= m.groupRelays.size)
            assertEquals(m.sources.size, layout.sources.size)
            assertEquals(m.outlets.size, layout.outlets.size)
        }
    }

    @Test fun `a relay at both ends is one relay in two places`() {
        val m = map(RiverMap.Lists(read = listOf("wss://A.example.com/"), write = listOf("wss://a.example.com", "wss://b.example.com")))
        assertEquals(listOf("wss://a.example.com"), m.sources.map { it.id })
        assertTrue(m.sources[0].postsHere)
        assertEquals(listOf(true, false), m.outlets.map { it.readsHere })
    }

    @Test fun `follows count once each and only read relays flow`() {
        val posts = mapOf("p1" to listOf("wss://a.example.com", "wss://a.example.com/"),
            "p2" to listOf("wss://a.example.com", "wss://far.example.com"), "stranger" to listOf("wss://a.example.com"))
        val m = map(RiverMap.Lists(read = listOf("wss://a.example.com")), listOf("p1", "p2", "p2"), posts)
        assertEquals(listOf("wss://a.example.com", "wss://far.example.com"), m.sources.map { it.id })
        assertEquals(listOf("p1", "p2"), m.sources[0].people)
        assertEquals(listOf(true, false), m.sources.map { it.flows })
        assertTrue(RiverLayout(m, 402f).inflow.all { it.relay == 0 })
    }

    @Test fun `own vaults, this phone and blocked relays are not on the river`() {
        val m = map(
            RiverMap.Lists(read = listOf("ws://127.0.0.1:3355", "wss://vault.example.com", "wss://bad.example.com", "wss://ok.example.com"),
                write = listOf("wss://vault.example.com?pulled=1", "wss://ok.example.com"),
                blocked = listOf("wss://bad.example.com"), own = listOf("wss://vault.example.com", "")),
            listOf("p"), mapOf("p" to listOf("wss://bad.example.com", "ws://192.168.1.4", "wss://x.onion")),
        )
        assertEquals(listOf("wss://ok.example.com"), m.sources.map { it.id })
        assertEquals(listOf("wss://ok.example.com"), m.outlets.map { it.id })
    }

    @Test fun `every read relay is drawn past the cap`() {
        val m = map(RiverMap.Lists(read = (0 until 200).map { "wss://r$it.example.com" }), listOf("p"),
            mapOf("p" to (0 until 50).map { "wss://f$it.example.com" }))
        assertEquals(200, m.sources.size)
        assertEquals(250, m.relaysKnown)
    }

    @Test fun words() {
        val lists = RiverMap.Lists(read = listOf("wss://a.example.com"), write = listOf("wss://a.example.com"), messages = listOf("wss://dm.example.com"))
        val posts = mapOf("p" to listOf("wss://a.example.com", "wss://far.example.com"))
        val m = map(lists, listOf("p"), posts, mapOf("p" to listOf("wss://a.example.com")))
        fun line(m: RiverMap, id: String) = RiverMap.line(m.sources.first { it.id == id })
        assertEquals("1 person you follow posts here. You post here too", line(m, "wss://a.example.com"))
        assertEquals("Your messages arrive here", line(m, "wss://dm.example.com"))
        assertEquals("1 person you follow posts here. Not read right now", line(m, "wss://far.example.com"))
        // The engine picks those itself, so "not read" could be untrue.
        assertEquals("1 person you follow posts here", line(map(lists.copy(engineReadsFollows = true), listOf("p"), posts), "wss://far.example.com"))
        assertEquals("You read and post here. 1 person you follow reads here", RiverMap.line(m.outlets[0]))
    }

    // Layout

    private val busy: RiverMap = run {
        val people = (0 until 300).map { "person$it" }
        val relays = (0 until 40).map { "wss://r$it.example.com" }
        val posts = people.withIndex().associate { (i, p) -> p to listOf(relays[i % 7], relays[i % 40]) }
        map(RiverMap.Lists(read = relays.take(24), write = relays.take(9)), people, posts, posts, groups = 11, devices = 5)
    }

    @Test fun `the same relay sits in the same spot every time, and where iPhone puts it`() {
        val a = RiverLayout(busy, 402f)
        val b = RiverLayout(busy, 402f)
        assertEquals(a.sources, b.sources)
        assertEquals(a.inflow.map { it.people.toList() }, b.inflow.map { it.people.toList() })
        // The first number iOS gets for this key: a change moves every relay on everyone's river.
        assertEquals(0.542852520942688, RiverLayout.Seeded("wss://a.example.com").unit(), 0.000001)
    }

    @Test fun `relays keep their place while more lists load`() {
        val read = listOf("wss://a.example.com", "wss://b.example.com")
        val follows = (0 until 40).map { "p$it" }
        val posts = follows.withIndex().associate { (i, p) -> p to listOf("wss://b.example.com", "wss://r${i % 20}.example.com") }
        val scene = RiverScene { 0.0 }
        scene.load(map(RiverMap.Lists(read = read)), 402f)
        fun spots() = scene.map.sources.map { it.id }.zip(scene.layout.sources).toMap()
        val before = spots()
        scene.load(map(RiverMap.Lists(read = read + "wss://r3.example.com"), follows, posts), 402f)
        assertEquals(22, scene.layout.sources.size)
        for ((id, spot) in before) assertEquals(spot, spots()[id])
        // Nor when only a device's status changed.
        val settled = spots()
        scene.load(map(RiverMap.Lists(read = read + "wss://r3.example.com"), follows, posts, devices = 3), 402f)
        assertEquals(settled, spots())
        scene.load(busy, 402f)
        val many = scene.layout.sources
        scene.load(busy.copy(devices = busy.devices.drop(1)), 402f)
        assertEquals(many, scene.layout.sources)
    }

    /** Tod saw "nostr.wine" on the dot of the relay above it. The same sixty rounds as iOS. */
    @Test fun `no incoming name touches any dot on a phone`() {
        val real = listOf("relay.damus.io", "relay.primal.net", "nostr.wine", "nos.lol", "relay.ditto.pub", "relay.snort.social", "offchain.pub")
        val page = Rect(0f, RiverLayout.PAGE_TOP, 402f, RiverLayout.HEIGHT)
        for (round in 0 until 60) {
            val hosts = if (round == 0) real else real.map { "${it.take(9)}$round.example.com" }
            // Forty more relays that nothing is read from stand around them.
            val people = (0 until 300).map { "p$it" }
            val posts = people.withIndex().associate { (i, p) -> p to listOf("wss://${hosts[i % 7]}", "wss://far${round}x${i % 40}.example.com") }
            val m = map(RiverMap.Lists(read = hosts.map { "wss://$it" }), people, posts)
            // Every other time all of them already stood there, not streaming yet.
            val early = map(RiverMap.Lists(), people, posts)
            val seats = if (round % 2 == 0) emptyMap() else early.sources.map { it.id }.zip(RiverLayout(early, 402f).sources).toMap()
            val dots = RiverLayout(m, 402f, seats).sources.zip(m.sources) { at, source -> RiverLayout.Dot(at, RiverLayout.dotRadius(source)) }
            assertEquals(7, m.sources.count { it.flows })
            assertEquals(47, dots.size)
            val plates = ArrayList<Rect>()
            m.sources.forEachIndexed { i, source ->
                if (!source.flows) return@forEachIndexed
                val plate = RiverLayout.namePlate(RiverLayout.nameSize(source.name), dots[i].center, dots[i].radius, dots, plates, page) ?: return@forEachIndexed
                assertTrue(plate.left >= page.left && plate.right <= page.right && plate.top >= page.top && plate.bottom <= page.bottom)
                for (dot in dots) {
                    val near = Offset(dot.center.x.coerceIn(plate.left, plate.right), dot.center.y.coerceIn(plate.top, plate.bottom))
                    assertTrue("round $round: ${source.name}", RiverLayout.distance(near, dot.center) >= dot.radius)
                }
                assertTrue(plates.none(plate::overlaps))
                plates += plate
            }
            // Hiding a name is the last resort. Relays that keep an old spot have less room.
            assertTrue("round $round: ${plates.size}", plates.size >= if (round == 0) 7 else if (round % 2 == 0) 6 else 5)
        }
    }

    @Test fun `coming in keeps the middle's name clear of My Relays and the dock`() {
        val scene = RiverScene { 0.0 }
        scene.reduceMotion = true
        scene.load(busy, 402f)
        scene.fly(RiverPlace.COMING_IN, phone)
        scene.tick(0.0)
        fun y(world: Float) = scene.camera.screen(Offset(scene.layout.core.x, world), phone).y / phone.height
        // On a phone the name ends 27 points under the middle's centre, and My Relays starts at 82.6% of the screen.
        assertTrue(y(scene.layout.core.y + 27) < 0.826f)
        // The highest relay with a name is still under the menu.
        assertTrue(y(132f) > 0.13f)
        assertEquals(RiverPlace.COMING_IN, scene.place)
    }

    @Test fun `streams run straight into the top edge and straight out of the bottom one`() {
        for (width in listOf(402f, 655f, 1400f)) {
            val layout = RiverLayout(busy, width)
            val top = layout.core.y - RiverLayout.UNIT_EDGE
            val bottom = layout.core.y + RiverLayout.UNIT_EDGE
            // Half the shape's flat side.
            val half = RiverLayout.distance(RiverLayout.corner(2, RiverLayout.UNIT_RADIUS), RiverLayout.corner(3, RiverLayout.UNIT_RADIUS)) / 2
            assertTrue(layout.inflow.isNotEmpty() && layout.outflow.isNotEmpty())
            for (s in layout.inflow) {
                assertEquals(layout.sources[s.relay], Offset(s.xs[0], s.ys[0]))
                val near = s.ys.indices.filter { s.ys[it] > top - 35 }
                assertTrue(s.ys.last() > top && s.ys.last() < layout.core.y)
                assertTrue(near.all { s.xs[it] == s.xs.last() } && kotlin.math.abs(s.xs.last() - layout.core.x) < half)
                assertEquals(0f, s.loose.first(), 0f)
                assertEquals(0f, s.loose.last(), 0f)
            }
            for (s in layout.outflow) {
                assertTrue(s.ys.first() < bottom && s.ys.first() > layout.core.y)
                assertTrue(kotlin.math.abs(s.xs.first() - layout.core.x) < half)
                // Straight to its relay: never out past it and back in, as the W did.
                val end = layout.outlets[s.relay]
                val way = s.xs.indices.filter { s.ys[it] <= end.y }.map { s.xs[it] }
                assertTrue(way == way.sorted() || way == way.sortedDescending())
                assertTrue(s.xs.indices.minOf { RiverLayout.distance(Offset(s.xs[it], s.ys[it]), end) } < 4)
                // A reader of your posts sits past the relay, not before it.
                assertTrue(s.peopleY.all { it >= end.y - 1 })
            }
            assertTrue((layout.inflow + layout.outflow).all { s -> s.people.all { it >= 0 && it <= s.length } })
            // Centred, and evenly spread, on both edges.
            for (ends in listOf(layout.inflow.map { it.xs.last() }, layout.outflow.map { it.xs.first() })) {
                assertEquals(layout.core.x, (ends.first() + ends.last()) / 2, 0.01f)
                val gaps = ends.zipWithNext { a, b -> b - a }
                assertTrue(gaps.all { it > 0 && kotlin.math.abs(it - gaps[0]) < 0.01f })
            }
        }
    }

    /** Read from, messages arrive, both: each gets its own lines, and a relay that does both gets both. */
    @Test fun `a relay gets a line for each thing that arrives`() {
        val people = (0 until 30).map { "p$it" }
        val all = listOf("read", "messages", "both").map { "wss://$it.example.com" }
        val m = map(RiverMap.Lists(read = listOf(all[0], all[2]), messages = listOf(all[1], all[2])), people, people.associateWith { all })
        for (width in listOf(402f, 1400f)) {
            val layout = RiverLayout(m, width)
            fun lines(id: String, messages: Boolean) = layout.inflow.filter { m.sources[it.relay].id == id && it.messages == messages }
            assertEquals(listOf(4, 0, 4), all.map { lines(it, false).size })
            assertEquals(listOf(0, RiverLayout.MESSAGE_LINES, RiverLayout.MESSAGE_LINES), all.map { lines(it, true).size })
            // Whoever posts there is on the lines that are read, never on a message line.
            assertTrue(layout.inflow.filter { it.messages }.all { it.people.isEmpty() })
            assertEquals(people.size, lines(all[2], false).sumOf { it.people.size })
            // Side by side, each kind together.
            val kinds = layout.inflow.filter { m.sources[it.relay].id == all[2] }.sortedBy { it.xs.last() }.map { it.messages }
            assertEquals(1, kinds.zipWithNext().count { (a, b) -> a != b })
            // Far enough apart on the way that both colors show.
            val read = lines(all[2], false).flatMap { s -> s.xs.indices.map { Offset(s.xs[it], s.ys[it]) } }
            for (s in lines(all[2], true)) {
                assertTrue((0 until 23).maxOf { i -> read.minOf { RiverLayout.distance(it, Offset(s.xs[i], s.ys[i])) } } > 5)
            }
        }
        assertEquals(MessageColor, RiverCardWords.of(RiverPick.Source(all[1]), m)!!.tint)
    }

    @Test fun `every device fits inside the opened middle, apart and balanced`() {
        for (count in 1..9) {
            val layout = RiverLayout(map(devices = count), 402f)
            assertEquals(minOf(count, RiverLayout.MAX_DEVICES + 1), layout.devices.size)
            val room = RiverLayout.edge(RiverLayout.UNIT_OPEN_RADIUS)
            layout.devices.forEachIndexed { i, a ->
                assertTrue(RiverLayout.distance(a, layout.core) + RiverLayout.CORE_RADIUS < room)
                for (b in layout.devices.drop(i + 1)) assertTrue(RiverLayout.distance(a, b) > 2 * RiverLayout.CORE_RADIUS + 5)
            }
            assertEquals(layout.core.x, layout.devices.map { it.x }.average().toFloat(), 0.01f)
        }
    }

    /** One circle for each relay on top of Messages, in its order, with its groups inside. */
    @Test fun `a circle is a group relay, not a group`() {
        fun entry(relay: String, id: String, name: String) = GroupList10009.Entry(GroupRef("wss://$relay", id), name)
        val entries = listOf(entry("a.example.com", "1", "Zebra"), entry("b.example.com", "2", "Darn"), entry("a.example.com", "3", "Apple"))
        val lastAt = mapOf("1" to 5L, "2" to 9L, "3" to 2L)
        val rows = GroupRelayRows.build(entries, emptyMap(), emptyMap(), emptySet(), emptyMap<String, RelayPageStore.Entry>(),
            entries.associate { GroupRelayRows.key(it.ref) to GroupRelayRows.Saved(it.name!!, null, lastAt.getValue(it.ref.groupId)) })
            .map { if (it.url == "wss://a.example.com") it.copy(name = "Alpha") else it }
        val members = mapOf("1" to listOf("bob", "ann"), "2" to listOf("ann"))
        val map = RiverMap(groupRelays = rows.map { relay ->
            RiverMap.GroupRelay.of(relay, { members[it.groupId] }, { it.replace("Darn", "D***") })
        }, devices = map().devices)
        assertEquals(rows.map { it.url }, map.groupRelays.map { it.id })
        assertEquals(listOf("b.example.com", "Alpha"), map.groupRelays.map { it.name })
        assertEquals(listOf(listOf("D***"), listOf("Zebra", "Apple")), map.groupRelays.map { r -> r.groups.map { it.name } })
        assertEquals(listOf(2, null), map.groupRelays[1].groups.map { it.people })
        assertEquals(listOf("ann", "bob"), map.groupRelays[1].people)
        assertEquals(2, RiverLayout(map, 402f).groups.size)
        assertEquals(listOf("1 group", "2 groups on a.example.com"), map.groupRelays.map { RiverMap.line(it) })
        assertTrue(map.summary, "2 group relays" in map.summary)
        assertEquals(map.groupRelays[1].groups, RiverCardWords.of(RiverPick.GroupRelay("wss://a.example.com"), map)!!.groups)
    }

    @Test fun `groups fill both sides without touching each other or the opened middle`() {
        for (width in listOf(402f, 655f, 1400f)) for (count in listOf(1, 2, 3, 5, 8, 13, 24, 48, 60)) {
            val layout = RiverLayout(map(groups = count, devices = 7), width)
            assertEquals(minOf(count, 48), layout.groups.size)
            assertEquals((layout.groups.size + 1) / 2, layout.groups.count { it.center.x < layout.core.x })
            layout.groups.forEachIndexed { i, a ->
                assertTrue(a.center.x - a.radius >= 0 && a.center.x + a.radius <= width)
                for (b in layout.groups.drop(i + 1)) assertTrue(RiverLayout.distance(a.center, b.center) > a.radius + b.radius)
                assertTrue(RiverLayout.distance(a.center, layout.core) > a.radius + RiverLayout.UNIT_OPEN_RADIUS)
            }
        }
    }

    @Test fun `the relays you post to sit evenly on both sides`() {
        fun at(count: Int, width: Float = 402f) =
            RiverLayout(map(RiverMap.Lists(write = (0 until count).map { "wss://w$it.example.com" })), width).outlets
        for (count in 1..30) for (width in listOf(402f, 655f, 1400f)) {
            val spots = at(count, width)
            assertEquals(count, spots.size)
            // Its mirror image is there on the other side, and none is straight under another.
            for (p in spots) assertTrue("$count", spots.any { kotlin.math.abs(it.x + p.x - width) < 0.01f && it.y == p.y })
            assertEquals(count, spots.map { it.x }.toSet().size)
            assertTrue(spots.all { it.x in 40f..width - 40 && it.y in 590f..700f })
        }
        // On a phone, no stream touches another relay on the way to its own.
        for (count in 2..7) {
            val layout = RiverLayout(map(RiverMap.Lists(write = (0 until count).map { "wss://w$it.example.com" })), 402f)
            for (s in layout.outflow) layout.outlets.forEachIndexed { i, dot ->
                if (i != s.relay) assertTrue("$count", s.xs.indices.filter { s.ys[it] < layout.outlets[s.relay].y }
                    .all { RiverLayout.distance(Offset(s.xs[it], s.ys[it]), dot) > 9 })
            }
        }
    }

    @Test fun `a tablet uses its width`() {
        assertEquals(402f, RiverLayout.worldWidth(Size(402f, 874f)), 0.01f)
        assertEquals(1400f, RiverLayout.worldWidth(Size(1400f, 874f)), 0.01f)
        assertEquals(402f, RiverLayout.worldWidth(Size.Zero), 0f)
        val wide = RiverLayout(busy, 1400f).sources
        assertTrue(wide.minOf { it.x } < 200 && wide.maxOf { it.x } > 1200)
    }

    // Camera and places

    private val phone = Size(1080f, 2400f)

    @Test fun `a pinch keeps the point under the fingers`() {
        val camera = RiverCamera()
        val finger = Offset(320f, 1100f)
        val held = camera.world(finger, phone)
        camera.pinch(3f, held, finger, phone, 402f)
        assertEquals(finger.x, camera.screen(held, phone).x, 0.1f)
        assertEquals(finger.y, camera.screen(held, phone).y, 0.1f)
        camera.pinch(500f, held, finger, phone, 402f)
        assertEquals(RiverCamera.MAX_ZOOM, camera.zoom, 0f)
        camera.drag(Offset(1e6f, 1e6f), phone, 402f)
        assertEquals(Offset.Zero, camera.center)
    }

    @Test fun `a flight lands and then holds still`() {
        val camera = RiverCamera()
        camera.fly(Offset(80f, 437f), 3f)
        var steps = 0
        while (camera.flying && steps < 600) { camera.step(1 / 60.0); steps++ }
        assertTrue(steps < 180)
        assertEquals(Offset(80f, 437f), camera.center)
        assertEquals(3f, camera.zoom, 0f)
        camera.fly(Offset(201f, 437f), 1f, animated = false)
        assertFalse(camera.flying)
        assertEquals(1f, camera.zoom, 0f)
    }

    @Test fun `each place is where its menu row goes`() {
        val scene = RiverScene { 0.0 }
        scene.reduceMotion = true
        scene.load(busy, 402f)
        for (place in RiverPlace.entries) {
            scene.fly(place, phone)
            scene.tick(0.0)
            assertEquals(place, scene.place)
        }
        assertEquals(listOf(RiverPlace.ALL, RiverPlace.DEVICES), RiverPlace.entries.filter { it.shows(map()) })
    }

    private val middle = Offset(540f, 1200f)

    private fun RiverScene.run(seconds: Double, from: Double = 0.0): Double {
        var time = from
        while (time < from + seconds) { time += 0.016; tick(time) }
        return time
    }

    @Test fun `the middle opens where it is tapped and only then shows devices`() {
        val scene = RiverScene { 0.0 }
        scene.load(busy, 402f)
        assertEquals(RiverPick.Unit, scene.hit(middle, phone, 2.6f))
        scene.fly(RiverPlace.DEVICES, phone)
        assertTrue(scene.open)
        val time = scene.run(3.0)
        assertEquals(1f, scene.opened, 0f)
        assertEquals(RiverPick.Device("d0"), scene.hit(middle, phone, 2.6f))
        // Between two devices it stays open; past its edge it is somewhere else.
        assertTrue(scene.onUnit(scene.camera.screen(scene.layout.core + Offset(24f, 0f), phone), phone))
        assertFalse(scene.onUnit(Offset(540f, 500f), phone))
        scene.fly(RiverPlace.ALL, phone)
        assertFalse(scene.open)
        scene.run(3.0, time)
        assertEquals(0f, scene.opened, 0f)
        assertEquals(RiverPick.Unit, scene.hit(middle, phone, 2.6f))
    }

    @Test fun `zooming out closes the middle, zooming in keeps it`() {
        val scene = RiverScene { 0.0 }
        scene.load(busy, 402f)
        scene.fly(RiverPlace.DEVICES, phone)
        var time = scene.run(3.0)
        fun pinch(zoom: Float) = scene.camera.pinch(zoom, scene.layout.core, middle, phone, 402f)
        pinch(4f)
        time = scene.run(1.0, time)
        assertTrue(scene.open)
        pinch(1.2f)
        scene.run(3.0, time)
        assertFalse(scene.open)
        assertEquals(0f, scene.opened, 0f)
    }

    @Test fun `under reduced motion the middle opens at once`() {
        val scene = RiverScene { 0.0 }
        scene.reduceMotion = true
        scene.load(busy, 402f)
        scene.fly(RiverPlace.DEVICES, phone)
        assertEquals(1f, scene.opened, 0f)
        scene.close()
        assertEquals(0f, scene.opened, 0f)
    }

    @Test fun `a swipe goes to the next place that has something in it`() {
        fun swipe(x: Float, y: Float, from: RiverPlace, m: RiverMap = busy) = RiverPlace.swipe(Offset(x, y), from, m)
        assertEquals(RiverPlace.COMING_IN, swipe(0f, 400f, RiverPlace.ALL))
        assertEquals(RiverPlace.GOING_OUT, swipe(0f, -400f, RiverPlace.ALL))
        assertEquals(RiverPlace.GROUPS_RIGHT, swipe(-400f, 0f, RiverPlace.DEVICES))
        assertEquals(RiverPlace.DEVICES, swipe(400f, 0f, RiverPlace.GROUPS_RIGHT))
        assertNull(swipe(0f, 400f, RiverPlace.COMING_IN))
        assertNull(swipe(100f, 100f, RiverPlace.ALL))
        assertNull(swipe(-400f, 0f, RiverPlace.ALL, map()))
    }

    // Notes and the clock

    @Test fun `only notes from relays on the river fly, and never too many`() {
        var time = 0.0
        val scene = RiverScene { time }
        scene.load(busy, 402f)
        scene.arrive(mapOf("ws://127.0.0.1:3355" to 5))
        scene.tick(0.0)
        assertTrue(scene.flights.isEmpty())
        scene.arrive(mapOf("wss://r0.example.com" to 100_000))
        while (time < 60) { time += 0.033; scene.tick(time); assertTrue(scene.flights.size <= RiverScene.MAX_FLIGHTS) }
        assertTrue("they land", scene.flights.isEmpty())
    }

    @Test fun `the clock sleeps when nothing moves and a note wakes it`() {
        var time = 0.0
        val scene = RiverScene { time }
        scene.load(busy, 402f)
        while (time < 19) { time += 0.033; scene.tick(time) }
        assertTrue(scene.awake)
        while (time < 21) { time += 0.033; scene.tick(time) }
        assertFalse(scene.awake)
        scene.arrive(mapOf("wss://r0.example.com" to 1))
        assertTrue(scene.awake)
        time += 0.033; scene.tick(time)
        assertEquals(1, scene.flights.size)
    }

    @Test fun `reduced motion - nothing flies or flows and the clock sleeps at once`() {
        var time = 0.0
        val scene = RiverScene { time }
        scene.reduceMotion = true
        scene.load(busy, 402f)
        scene.arrive(mapOf("wss://r0.example.com" to 3))
        while (time < 1) { time += 0.033; scene.tick(time) }
        assertTrue(scene.flights.isEmpty())
        assertEquals(0.0, scene.current, 0.0)
        assertFalse(scene.awake)
    }

    @Test fun `traffic counts notes by relay until taken`() {
        val traffic = RiverTraffic()
        repeat(3) { traffic.add("wss://a") }
        traffic.add("wss://b")
        assertEquals(mapOf("wss://a" to 3, "wss://b" to 1), traffic.take())
        assertTrue(traffic.take().isEmpty())
    }
}
