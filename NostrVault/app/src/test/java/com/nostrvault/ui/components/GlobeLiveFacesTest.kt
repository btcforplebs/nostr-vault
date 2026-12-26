package com.nostrvault.ui.components

import androidx.compose.ui.graphics.Color
import com.nostrvault.data.model.GlobeSphereField
import com.nostrvault.data.model.TrustMapOuter
import com.nostrvault.data.model.TrustPath
import com.nostrvault.data.model.WotLiveSession
import com.nostrvault.data.model.WotLiveSession.Kind
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Live rings on the globe: a still ring on a normal-size face, for people the globe had no face for too. */
class GlobeLiveFacesTest {
    private fun pk(i: Int) = i.toString(16).padStart(8, '0').repeat(8)
    private val me = pk(1)
    private val ring = (2..40).map(::pk)
    private val haze = (100..160).map(::pk)

    private fun session(id: String, kind: Kind, vararg who: String) =
        WotLiveSession(id, kind, id, who.toList(), who.size, null, null)

    private fun globe() = GlobeScene(phone = true).apply {
        load(TrustFrame(me, ring, true, TrustPath(TrustPath.Reach.YOU, emptyList(), false)), me, me, ring.toSet(), haze, ringFaces = ring.take(10))
        var t = nowSeconds()
        repeat(90) { tick(t); t += 1.0 / 30 }
    }

    private fun GlobeScene.spotAt(key: String): GlobeScene.Spot? { prepare(1080f, 2400f, 2.6f); return spot(key) }

    /** Someone with a star but no face, on the near side. */
    private fun GlobeScene.nearStar(from: List<String>) = from.first { key -> screenPoint(key, 1080f, 2400f)!!.front > 0.8 }

    @Test fun `a stream's ring wins over a room's`() {
        val rings = WotLiveLens.rings(listOf(session("r", Kind.ROOM, me, pk(2)), session("s", Kind.STREAM, me), session("q", Kind.ROOM, me)))
        assertEquals(Color.Red, rings[me])
        assertEquals(WotLiveLens.color(Kind.ROOM), rings[pk(2)])
    }

    @Test fun `someone in the haze who goes live gets a face the size of the others`() {
        val scene = globe()
        val key = scene.nearStar(haze)
        assertNull(scene.spotAt(key))
        scene.setLive(mapOf(key to Color.Red))
        assertTrue(key in scene.faceKeys)
        var t = nowSeconds()
        repeat(60) { scene.tick(t); t += 1.0 / 30 }
        val live = scene.spotAt(key)!!
        assertFalse(live.ember)
        assertEquals(Color.Red, live.tint)
        val other = scene.spots.filter { !it.core && it.key != key && !it.ember }
        assertTrue("never larger than a ring face can be", live.r <= other.maxOf { it.r } * 1.25)
        scene.setLive(emptyMap())
        assertFalse(key in scene.faceKeys)
    }

    @Test fun `in a crowd everyone live on the near side has a face`() {
        val scene = globe()
        val near = (ring + haze).filter { scene.screenPoint(it, 1080f, 2400f)!!.front > 0.8 }
        scene.setLive(near.associateWith { Color.Red })
        var t = nowSeconds()
        repeat(60) { scene.tick(t); t += 1.0 / 30 }
        assertEquals(emptyList<String>(), near.filter { scene.screenPoint(it, 1080f, 2400f)!!.front > 0.8 && scene.spotAt(it)?.ember != false })
    }

    @Test fun `a live person is never one of the small dim faces`() {
        val key = haze.first()
        val scene = GlobeScene(phone = true)
        scene.load(TrustFrame(me, ring, true, TrustPath(TrustPath.Reach.YOU, emptyList(), false)), me, me, ring.toSet(), haze, layerFaces = listOf(key))
        var t = nowSeconds()
        val end = t + 200
        fun near() = scene.screenPoint(key, 1080f, 2400f)!!.front > 0.8
        repeat(30) { scene.tick(t); t += 1.0 / 30 }
        while (!near() && t < end) { scene.camera.drag(20.0, 0.0, t); scene.tick(t); t += 1.0 / 30 }
        repeat(30) { scene.tick(t); t += 0.001 }
        val plain = scene.spotAt(key)!!
        scene.setLive(mapOf(key to Color.Red))
        scene.tick(t + 0.001)
        val live = scene.spotAt(key)!!
        assertTrue("${live.r} ${plain.r}", live.r > plain.r * 1.05)
        assertTrue(live.alpha > plain.alpha * 1.05)
    }

    @Test fun `the clock wakes for a change only, and sleeps with rings on`() {
        val scene = globe()
        var t = nowSeconds()
        fun sleep() { while (scene.awake && t < nowSeconds() + 60) { scene.tick(t); t += 1.0 / 30 } }
        sleep(); assertFalse(scene.awake)
        val rings = mapOf(ring[0] to Color.Red)
        scene.setLive(rings); assertTrue(scene.awake)
        sleep(); assertFalse("a still ring needs no clock", scene.awake)
        scene.setLive(HashMap(rings)); assertFalse("the same people are no change", scene.awake)
    }

    @Test fun `someone just live fades in`() {
        val fades = GlobeSeatFades()
        fades.begin()
        assertEquals(1.0, fades.step("old", true, 0.03, false), 0.0)
        assertTrue(fades.step("new", true, 0.03, false, fadesIn = true) < 0.5)
        assertEquals("Reduce Motion cuts", 1.0, fades.step("cut", true, 0.03, true, fadesIn = true), 0.0)
    }

    @Test fun `on a hop's sphere a live person shows without a picture, haze too, but not over the inner globe`() {
        val dust = (200..500).map(::pk)
        val sphere = TrustMapOuter.Ring(3, ring, haze = dust)
        val turn = doubleArrayOf(1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0)
        fun faces(live: Set<String>, hole: Triple<Double, Double, Double>? = null): Set<String> {
            GlobeHopSphere.prepare(Any(), listOf(GlobeHopSphere.Placed(sphere, androidx.compose.ui.geometry.Offset(500f, 900f), 480.0, 1.0, 1.0)),
                turn, GlobeSphereField.pole(me), emptySet(), null, hole, 2.6f, lite = false, live = live)
            return live.filterTo(HashSet()) { GlobeHopSphere.face(it) != null }
        }
        val everyone = (ring + dust).toSet()
        val key = dust.first { it in faces(setOf(it)) }
        assertNotNull(key)
        assertTrue(ring.any { it in faces(setOf(it)) })
        val crowd = everyone.filter { it in faces(setOf(it)) }.take(GlobeHopSphere.maxFaces(lite = false)).toSet()
        assertEquals("up to the sphere's faces, overlapping costs nobody live theirs", crowd, faces(crowd))
        assertTrue("only the near side", faces(everyone).size < everyone.size)
        val at = GlobeHopSphere.face(key) ?: run { faces(setOf(key)); GlobeHopSphere.face(key)!! }
        assertEquals("over the inner globe: no seat", emptySet<String>(), faces(setOf(key), Triple(at.x, at.y, 60.0)))
        GlobeHopSphere.clear()
    }

    @Test fun `the list's words`() {
        val names = mapOf(pk(2) to "Ana", pk(3) to "Ben", pk(4) to "Cy")
        val room = session("Tea", Kind.ROOM, pk(2), pk(3), pk(4)).copy(headcount = 9)
        assertEquals("Ana, Ben +1", WotLiveWords.people(room, names::getValue))
        assertEquals("Maybe Ana, Ben +1", WotLiveWords.people(room.copy(unconfirmed = setOf(pk(3))), names::getValue))
        assertEquals("Tea · 9 here", WotLiveWords.detail(room))
        assertEquals("Ana", WotLiveWords.people(session("Show", Kind.STREAM, pk(2), pk(3)), names::getValue))
    }
}
