package com.nostrvault.fips

import com.nostrvault.relay.HavenConfig
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** My Devices says "through a public seed" or "your network blocks the mesh" instead of a plain Offline. */
class MeshReachTest {
    // Random test keys, nobody's.
    private val box = "npub1k3rr0umjwn65yz8en8s3cmpxya72k7swcuj98anxkvhq26qmnrkqduad7c"
    private val phone = "npub197rquuc9m0dx7ccvv46tz4ayzm7f7j4fy8pm6yvhfej50mt7z65s7ga2vz"
    private val seed = "npub1v9aafscx5r7l5zk7h73z8wyhgx9uys2mflgvl3m20pzflthazceqnma53d"
    private val now = 2_000_000_000L

    private fun cfg(middle: String = FipsMeshSettings.MIDDLE_PUBLIC) =
        HavenConfig().copy(fipsPeers = listOf(box, phone), fipsMesh = HavenConfig().fipsMesh.copy(middleServer = middle))

    private fun st(peers: List<String>, sessions: List<String> = emptyList(), up: Long = 60) =
        FipsStatus(running = true, uptimeSeconds = up, peers = peers, sessions = sessions)

    @Test fun `a box reached only through a seed is on the mesh, not Offline`() {
        val list = MeshReach.devices(cfg(), st(peers = listOf(seed), sessions = listOf(box)))
        val b = list.first { it.npub == box }
        assertFalse(b.inReach); assertTrue(b.viaSeed); assertTrue(b.reached); assertFalse(b.blocked)
        assertEquals("On the mesh through a public seed · slower", MyDevicesRules.rowText(b, now))
        assertEquals("In reach through a public seed", MeshReach.deviceLine(b))
        assertEquals("On · 1 of 2 devices in reach", MyDevicesRules.statusLine(true, list))
        assertEquals("Offline", MyDevicesRules.rowText(list.first { it.npub == phone }, now))
    }

    @Test fun `a direct link wins over a session`() {
        val b = MeshReach.devices(cfg(), st(peers = listOf(box), sessions = listOf(box))).first { it.npub == box }
        assertTrue(b.inReach); assertFalse(b.viaSeed)
        assertEquals(MyDevicesRules.SHARING_LINE, MyDevicesRules.rowText(b, now))
    }

    @Test fun `nothing linked after 30 s with seeds on is a blocked network`() {
        val list = MeshReach.devices(cfg(), st(peers = emptyList(), up = 30))
        assertTrue(list.all { it.blocked })
        assertEquals("Your network blocks the mesh (UDP)", MyDevicesRules.rowText(list[0], now))
        assertEquals("On · your network blocks the mesh (UDP)", MyDevicesRules.statusLine(true, list))
    }

    @Test fun `not blocked while starting, with a seed linked, with seeds off, or with the mesh off`() {
        assertFalse(MeshReach.devices(cfg(), st(peers = emptyList(), up = 29))[0].blocked)
        assertFalse(MeshReach.devices(cfg(), st(peers = listOf(seed)))[0].blocked)
        assertFalse(MeshReach.devices(cfg(FipsMeshSettings.MIDDLE_NONE), st(peers = emptyList()))[0].blocked)
        assertFalse(MeshReach.devices(cfg(), FipsStatus(running = false, uptimeSeconds = 99))[0].blocked)
        val offline = MeshReach.devices(cfg(), st(peers = listOf(seed)))[0].copy(lastSeen = now - 7200)
        assertEquals("Offline · last shared 2 h ago", MyDevicesRules.rowText(offline, now))
    }

    @Test fun `status sessions parse, and old engines without them read empty`() {
        val json = Json { ignoreUnknownKeys = true }
        assertEquals(listOf(box), json.decodeFromString(FipsStatus.serializer(), """{"running":true,"peers":[],"sessions":["$box"]}""").sessions)
        assertTrue(json.decodeFromString(FipsStatus.serializer(), """{"running":true,"peers":[]}""").sessions.isEmpty())
    }
}
