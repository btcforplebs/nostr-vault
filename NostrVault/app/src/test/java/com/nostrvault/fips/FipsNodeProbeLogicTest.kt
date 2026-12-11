package com.nostrvault.fips

import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class FipsNodeProbeLogicTest {
    // The generator key and its address, pinned in fips-core, fips-apple BRIDGE_CONTRACT.md and haven-go's
    // TestFipsAddrOfMatchesUpstreamVector.
    private val g = "79be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798"
    private val gAddr = "fd13:2f39:a98c:31ba:addb:a652:5f5d:43f2"
    private val npub = "npub10xlxvlhemja6c4dqv22uapctqupfhlxm9h8z3k2e72q4k9hcz7vqpkge6d"
    private fun grant(addr: String = gAddr, n: String = npub) = """{"npub":"$n","addr":"$addr","block":[1,2],"listen":[]}"""
    private val up = """{"ok":"status","peers":[{"npub":"npub1a","connected":true},{"npub":"npub1b","connected":false}],"read_ms_ago":120,"asked_ms_ago":5,"read_error":null,"consecutive_failures":0}"""

    @Test fun fdAddressMatchesTheUpstreamVector() {
        assertEquals(gAddr, FipsNodeProbeLogic.fdAddress(g))
        assertNull(FipsNodeProbeLogic.fdAddress(g.dropLast(2)))
        assertNull(FipsNodeProbeLogic.fdAddress("zz".repeat(32)))
    }

    @Test fun runningNeedsAWorkingPeerRead() {
        assertEquals(FipsNodeState.Running(npub, gAddr, 1), FipsNodeProbeLogic.state(grant(), g, up))
        // Node off: upstream keeps its hub, so the grant still comes, but no read has worked.
        val off = """{"ok":"status","peers":[],"read_ms_ago":null,"asked_ms_ago":null,"read_error":null,"consecutive_failures":0}"""
        assertEquals(FipsNodeState.InstalledIdle, FipsNodeProbeLogic.state(grant(), g, off))
        val failing = up.replace("\"read_error\":null", "\"read_error\":\"no socket\"")
        assertEquals(FipsNodeState.InstalledIdle, FipsNodeProbeLogic.state(grant(), g, failing))
        assertEquals(FipsNodeState.InstalledIdle, FipsNodeProbeLogic.state(grant(), g, """{"error":"not_attached","message":"attach first"}"""))
        assertEquals(FipsNodeState.InstalledIdle, FipsNodeProbeLogic.state(grant(), g, null))
    }

    @Test fun aGrantWhoseAddressIsNotItsNpubsIsNotBelieved() {
        // Another spelling of the same address is fine.
        assertTrue(FipsNodeProbeLogic.state(grant("FD13:2F39:A98C:31BA:ADDB:A652:5F5D:43F2"), g, up) is FipsNodeState.Running)
        assertNull(FipsNodeProbeLogic.state(grant("fd00::1"), g, up))
        assertNull(FipsNodeProbeLogic.state(grant(), null, up))
        assertNull(FipsNodeProbeLogic.state(grant(n = "nsec1xyz"), g, up))
        assertNull(FipsNodeProbeLogic.state("not json", g, up))
    }

    @Test fun sameAddressReadsCompressedForms() {
        assertTrue(FipsNodeProbeLogic.sameAddress("fd00::1", "fd00:0:0:0:0:0:0:1"))
        assertTrue(FipsNodeProbeLogic.sameAddress("fd00::1%wlan0", "fd00::1"))
        assertFalse(FipsNodeProbeLogic.sameAddress("fd00::1", "fd00::2"))
        assertFalse(FipsNodeProbeLogic.sameAddress("", ""))
        assertFalse(FipsNodeProbeLogic.sameAddress("1::2::3", "1::2::3"))
    }

    @Test fun onlyTheFipsPackageGuardingTheServiceWithADangerousUseNodeIsTrusted() {
        val p = FipsNodeProbeLogic.PERMISSION
        val node = "org.fips.node"
        val dangerous = FipsNodeProbeLogic.PROTECTION_DANGEROUS
        assertTrue(FipsNodeProbeLogic.trustedService(node, p, node, dangerous))
        assertFalse(FipsNodeProbeLogic.trustedService("evil.app", p, node, dangerous))
        assertFalse(FipsNodeProbeLogic.trustedService(node, null, node, dangerous))
        assertFalse(FipsNodeProbeLogic.trustedService(node, p, null, dangerous))
        assertFalse(FipsNodeProbeLogic.trustedService(null, p, null, dangerous))
        // Tron M2: a squatter that defines USE_NODE first in its own package and guards its own service with it.
        assertFalse(FipsNodeProbeLogic.trustedService("evil.app", p, "evil.app", dangerous))
        // ...or defines it with protection normal (0) so nobody is prompted.
        assertFalse(FipsNodeProbeLogic.trustedService(node, p, node, 0))
        assertFalse(FipsNodeProbeLogic.trustedService(node, p, node, null))
    }

    @Test fun aPinnedCertMustMatch() {
        val pin = "ab".repeat(32)
        assertTrue(FipsNodeProbeLogic.certAccepted(emptyList()) { false })
        assertTrue(FipsNodeProbeLogic.certAccepted(listOf(pin)) { it.size == 32 && it.all { b -> b == 0xab.toByte() } })
        assertFalse(FipsNodeProbeLogic.certAccepted(listOf(pin)) { false })
        assertFalse(FipsNodeProbeLogic.certAccepted(listOf("zz")) { true })
    }

    @Test fun statusLineSaysNothingWhenAbsent() {
        assertNull(FipsNodeProbeLogic.statusLine(FipsNodeState.Absent))
        assertEquals("FIPS is installed but not running", FipsNodeProbeLogic.statusLine(FipsNodeState.InstalledIdle))
        assertEquals("Using FIPS · ${npub.take(10)}…${npub.takeLast(6)} · 1 linked", FipsNodeProbeLogic.statusLine(FipsNodeState.Running(npub, gAddr, 1)))
        assertEquals("Using FIPS · ${npub.take(10)}…${npub.takeLast(6)}", FipsNodeProbeLogic.statusLine(FipsNodeState.Running(npub, gAddr, 0)))
    }

    @Test fun gateMovesOnTwoMatchingAnswersAbout5sApart() {
        val gate = FipsNodeSwitchGate()
        val on = FipsNodeState.Running(npub, gAddr, 0)
        assertFalse(gate.offer(on, 0))
        assertFalse(gate.offer(on, 1_000)) // too close
        assertTrue(gate.offer(on, 5_000))
        assertEquals(on, gate.current)
        assertFalse(gate.offer(FipsNodeState.InstalledIdle, 10_000))
        assertFalse(gate.offer(FipsNodeState.InstalledIdle, 50_000)) // too old: starts over
        assertTrue(gate.offer(FipsNodeState.InstalledIdle, 55_000))
    }

    @Test fun ownBindingIsAskedOncePerNodeNpubAndOnlyWhenRunning() = runBlocking {
        val other = "npub1other"
        val mesh = "npub1mesh"
        val got = FipsNodeOwnBinding.nodesToBind(flowOf(
            FipsNodeState.NeedsPermission,
            FipsNodeState.Running(npub, gAddr, 0),
            FipsNodeState.Running(npub, gAddr, 2), // peers changed, same node
            FipsNodeState.InstalledIdle,
            FipsNodeState.Running(npub, gAddr, 0),
            FipsNodeState.Running(other, "fd00::2", 0), // reset or reinstall
        ), flowOf(mesh)).toList()
        assertEquals(listOf(npub, other), got)
    }

    @Test fun ownBindingWaitsForAMeshKey() = runBlocking {
        val states = kotlinx.coroutines.flow.MutableStateFlow<FipsNodeState>(FipsNodeState.Running(npub, gAddr, 0))
        val meshes = kotlinx.coroutines.flow.MutableStateFlow<String?>(null)
        val got = mutableListOf<String>()
        val job = launch(kotlinx.coroutines.Dispatchers.Unconfined) { FipsNodeOwnBinding.nodesToBind(states, meshes).collect { got += it } }
        assertEquals(emptyList<String>(), got) // no mesh key yet: nothing to sign with
        meshes.value = "npub1mesh" // the mesh is turned on for the first time
        assertEquals(listOf(npub), got)
        meshes.value = npub // a node npub equal to the mesh npub is never bound
        assertEquals(listOf(npub), got)
        job.cancel()
    }
}
