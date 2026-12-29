package com.nostrvault.ui.screens.relayriver

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.PhoneAndroid
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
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
            (0 until groups).map { RiverMap.Group("g$it", "Group $it", "groups.example.com", null) },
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
            assertTrue(layout.groups.size <= m.groups.size)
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
        assertEquals("Lives on r.example.com", RiverMap.line(RiverMap.Group("g", "G", "r.example.com", null)))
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

    @Test fun `streams run from their relay into this phone and out to their outlet`() {
        for (width in listOf(402f, 655f, 1400f)) {
            val layout = RiverLayout(busy, width)
            assertTrue(layout.inflow.isNotEmpty() && layout.outflow.isNotEmpty())
            for (s in layout.inflow) {
                assertEquals(layout.sources[s.relay], Offset(s.xs[0], s.ys[0]))
                assertTrue(RiverLayout.distance(s.point(s.length), layout.core) < RiverLayout.CORE_RADIUS)
                assertEquals(0f, s.loose.first(), 0f)
                assertEquals(0f, s.loose.last(), 0f)
            }
            for (s in layout.outflow) {
                assertTrue(RiverLayout.distance(s.point(0f), layout.core) < RiverLayout.CORE_RADIUS)
                assertTrue(s.xs.indices.minOf { RiverLayout.distance(Offset(s.xs[it], s.ys[it]), layout.outlets[s.relay]) } < 4)
                // A reader of your posts sits past the relay, not before it.
                assertTrue(s.peopleY.all { it >= layout.outlets[s.relay].y - 1 })
            }
            assertTrue((layout.inflow + layout.outflow).all { s -> s.people.all { it >= 0 && it <= s.length } })
        }
    }

    @Test fun `groups fill both sides without touching each other or the devices`() {
        for (width in listOf(402f, 655f, 1400f)) for (count in listOf(1, 2, 3, 5, 8, 13, 24, 48, 60)) {
            val layout = RiverLayout(map(groups = count, devices = 7), width)
            assertEquals(minOf(count, 48), layout.groups.size)
            assertEquals((layout.groups.size + 1) / 2, layout.groups.count { it.center.x < layout.core.x })
            layout.groups.forEachIndexed { i, a ->
                assertTrue(a.center.x - a.radius >= 0 && a.center.x + a.radius <= width)
                for (b in layout.groups.drop(i + 1)) assertTrue(RiverLayout.distance(a.center, b.center) > a.radius + b.radius)
                for (d in layout.devices) assertTrue(RiverLayout.distance(a.center, d) > a.radius + RiverLayout.DEVICE_RADIUS)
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
