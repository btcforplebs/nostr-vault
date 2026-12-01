package com.nostrvault.service.calls

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Logen 26ee9eed: no TURN ever, no LAN (home network) address ever leaves the phone. */
class CandidatePolicyTest {

    @Test fun `host candidates never leave, LAN or not`() {
        assertNull(CandidatePolicy.outgoing(cand("192.168.1.20", "host")))
        assertNull(CandidatePolicy.outgoing(cand("10.0.0.5", "host")))
        assertNull(CandidatePolicy.outgoing(cand("8.8.4.4", "host")))
        assertNull(CandidatePolicy.outgoing(cand("3c5b2f6e-1d9a-4b7e.local", "host")))
        assertNull(CandidatePolicy.outgoing(cand("2001:4860:4860::8888", "host")))
    }

    @Test fun `prflx candidates never leave (as web)`() {
        assertNull(CandidatePolicy.outgoing(cand("8.8.4.4", "prflx")))
    }

    @Test fun `relay candidates never leave (no TURN)`() {
        assertNull(CandidatePolicy.outgoing(cand("8.8.4.4", "relay", raddr = "8.8.8.8")))
    }

    @Test fun `public srflx leaves with its LAN raddr blanked`() {
        val out = CandidatePolicy.outgoing(cand("8.8.4.4", "srflx", raddr = "192.168.1.20"))
        assertNotNull(out)
        assertTrue(out!!.candidate.contains(" 8.8.4.4 "))
        assertTrue(out.candidate.contains("raddr 0.0.0.0 rport 0"))
        assertFalse(out.candidate.contains("192.168"))
    }

    @Test fun `srflx on a private or carrier address is dropped`() {
        listOf("192.168.0.2", "172.20.1.1", "10.1.1.1", "100.70.1.1", "169.254.1.1", "127.0.0.1", "fd00::1", "fe80::1")
            .forEach { assertNull(it, CandidatePolicy.outgoing(cand(it, "srflx"))) }
    }

    @Test fun `public IPv6 srflx is kept`() {
        assertNotNull(CandidatePolicy.outgoing(cand("2001:4860:4860::8888", "srflx", raddr = "fe80::1")))
    }

    @Test fun `garbage is dropped`() {
        assertNull(CandidatePolicy.outgoing(IceCandidate("", "0", 0)))
        assertNull(CandidatePolicy.outgoing(IceCandidate("candidate:1 1 udp", "0", 0)))
    }

    @Test fun `outgoing SDP carries no candidate and no LAN address`() {
        val out = CandidatePolicy.outgoingSdp(SDP_WITH_CANDIDATES)
        assertFalse(out.contains("a=candidate"))
        assertFalse(out.contains("end-of-candidates"))
        assertFalse(out.contains("192.168"))
        assertFalse(out.contains("8.8.4.4"))
        assertTrue(out.contains("c=IN IP4 0.0.0.0\r\n"))
        assertTrue(out.contains("a=rtcp:9 IN IP4 0.0.0.0\r\n"))
        assertTrue(out.contains("a=mid:0"))
    }

    @Test fun `public address check`() {
        assertTrue(CandidatePolicy.isPublicAddress("1.1.1.1"))
        assertTrue(CandidatePolicy.isPublicAddress("[2606:4700::1111]"))
        assertFalse(CandidatePolicy.isPublicAddress("::ffff:192.168.1.1"))
        assertFalse(CandidatePolicy.isPublicAddress("host.local"))
        assertEquals(false, CandidatePolicy.isPublicAddress("256.1.1.1"))
    }
}
