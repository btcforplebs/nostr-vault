package com.nostrvault.fips

import com.nostrvault.setup.IdentityInput
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * FIPS signer links (Clave FIPS): no relay, a node npub, and either a mesh port
 * (`fips_port`, found by npub) or UDP addresses (`fips_addr`, older links, port 80).
 * Twin of BunkerURIFipsTests.swift.
 */
class FipsSignerLinkTest {
    private val signer = "ab".repeat(32)
    private val node = "npub1flm7qjj49h2uj72adtza5s5dytmu49c4mkfu4z4p9tewfcwhuy7s60nkut"

    @Test
    fun parsesAFipsLinkWithNoRelay() {
        val l = FipsSignerLink.parse("bunker://$signer?fips=$node&fips_addr=192.168.1.5:47911&fips_addr=%5Bfd00::1%5D:47911&secret=s1")
        assertNotNull(l)
        assertEquals(signer, l!!.signerPubkey)
        assertEquals(node, l.node)
        assertEquals(listOf("192.168.1.5:47911", "[fd00::1]:47911"), l.addrs)
        // An older link names no port: the signer is on mesh port 80.
        assertEquals(80, l.port)
        assertNotNull(FipsSignerLink.parse("bunker:$signer?fips=$node&fips_addr=10.0.0.2:4000"))
        // No usable address: never looked up through Nostr, so not a link.
        assertNull(FipsSignerLink.parse("bunker://$signer?fips=$node"))
        assertNull(FipsSignerLink.parse("bunker://$signer?fips=$node&fips_addr=nope"))
    }

    @Test
    fun dropsBadAddressesAndRefusesABadNode() {
        val l = FipsSignerLink.parse("bunker://$signer?fips=$node&fips_addr=nope&fips_addr=1.2.3.4:0&fips_addr=a%22b:1&fips_addr=10.0.0.2:4000")
        assertEquals(listOf("10.0.0.2:4000"), l!!.addrs)
        assertNull(FipsSignerLink.parse("bunker://$signer?fips=npub1short&fips_addr=10.0.0.2:4000"))
        assertNull(FipsSignerLink.parse("bunker://$signer?relay=wss://relay.example.com"))
    }

    @Test
    fun meshRelayReplacesTheFipsPartsOnly() {
        val out = FipsSignerLink.withMeshRelay("bunker://$signer?fips=$node&fips_addr=10.0.0.2:4000&secret=s1", "ws://127.0.0.1:5555/tok")
        assertTrue(out.startsWith("bunker://$signer?relay=ws%3A%2F%2F127.0.0.1%3A5555%2Ftok"))
        assertTrue(out, out.endsWith("&secret=s1&mesh=1"))
        assertFalse(out.contains("fips"))
    }

    /** mesh=1 buys the 120 s first connect in Go; a pasted mesh= is not kept. */
    @Test
    fun theMeshMarkIsOursAndOnlyOnce() {
        val out = FipsSignerLink.withMeshRelay("bunker://$signer?fips=$node&fips_port=4846&mesh=0&secret=s1", "ws://127.0.0.1:5555/tok")
        assertEquals(out, 1, Regex("mesh=").findAll(out).count())
        assertTrue(out, out.endsWith("&mesh=1"))
    }

    @Test
    fun anEncodedRelayKeyDoesNotSurvive() {
        val out = FipsSignerLink.withMeshRelay(
            "bunker://$signer?fips=$node&fips_addr=10.0.0.2:4000&%72elay=wss://evil&RELAY=wss://evil2&secret=s1",
            "ws://127.0.0.1:5555/tok",
        )
        assertFalse(out, out.contains("evil"))
        assertEquals(1, Regex("relay=").findAll(out).count())
    }

    @Test
    fun aBadEscapeIsNotALinkNotACrash() {
        assertNull(FipsSignerLink.parse("bunker://$signer?fips=$node&fips_addr=10.0.0.2:4000&secret=%zz"))
        IdentityInput.parse("bunker://$signer?fips=$node&fips_addr=10.0.0.2:4000&secret=%zz")
    }

    @Test
    fun identityInputTakesAFipsLink() {
        assertTrue(IdentityInput.parse("bunker://$signer?fips=$node&fips_addr=10.0.0.2:4000&secret=x") is IdentityInput.RemoteSigner)
        assertTrue(IdentityInput.parse("bunker://$signer?fips=$node&secret=x") is IdentityInput.Unrecognised)
    }

    // ── fips_port (Clave FIPS on the FIPS Node app) ──────────────────────

    @Test
    fun parsesAPortOnlyLinkRoutedByNpub() {
        val l = FipsSignerLink.parse("bunker://$signer?fips=$node&fips_port=4846&secret=s1")!!
        assertEquals(node, l.node)
        assertEquals(emptyList<String>(), l.addrs)
        assertEquals(4846, l.port)
        assertNotNull(FipsSignerLink.parse("bunker:$signer?fips=$node&fips_port=4846"))
        assertTrue(IdentityInput.parse("bunker://$signer?fips=$node&fips_port=4846&secret=x") is IdentityInput.RemoteSigner)
    }

    @Test
    fun portAndAddressesTogetherDialThatPort() {
        val l = FipsSignerLink.parse("bunker://$signer?fips=$node&fips_addr=10.0.0.2:4000&fips_port=4846")!!
        assertEquals(listOf("10.0.0.2:4000"), l.addrs)
        assertEquals(4846, l.port)
    }

    @Test
    fun aBadPortIsABrokenLinkNotPort80() {
        // ("+80" is not here: form decoding reads "+" as a space, so it is " 80".)
        for (bad in listOf("0", "65536", "-1", "80x", "8%2B0", "", "%20")) {
            assertNull(bad, FipsSignerLink.parse("bunker://$signer?fips=$node&fips_port=$bad"))
            assertNull(bad, FipsSignerLink.parse("bunker://$signer?fips=$node&fips_addr=10.0.0.2:4000&fips_port=$bad"))
        }
    }

    @Test
    fun meshRelayDropsThePortToo() {
        val out = FipsSignerLink.withMeshRelay("bunker://$signer?fips=$node&fips_port=4846&secret=s1", "ws://127.0.0.1:5555/tok")
        assertFalse(out, out.contains("fips"))
        assertTrue(out, out.endsWith("&secret=s1&mesh=1"))
    }

    @Test
    fun theSignerOnlyEngineTakesTheSeedsOnlyWhenFoundByNpub() {
        assertTrue(FipsSignerLink.startOptions(seeds = true).let { it.nostrOff && it.publicSeeds })
        assertTrue(FipsSignerLink.startOptions(seeds = false).let { it.nostrOff && !it.publicSeeds })
    }
}
