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
    fun aBadAddressBreaksTheLinkAndABadNodeToo() {
        // One bad address is a broken link, not a link with fewer addresses (Tron's audit N1).
        assertNull(FipsSignerLink.parse("bunker://$signer?fips=$node&fips_addr=nope&fips_addr=1.2.3.4:0&fips_addr=a%22b:1&fips_addr=10.0.0.2:4000"))
        assertNull(FipsSignerLink.parse("bunker://$signer?fips=$node&fips_addr=10.0.0.2:4000&fips_addr=&fips_port=4846"))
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

    // ── Tron's Clave FIPS audit (2026-12-17) ─────────────────────────────

    /** N1: fips_addr is dialed over UDP, so only private or mesh IPs. */
    @Test
    fun onlyPrivateOrMeshAddressesAreDialed() {
        for (ok in listOf("10.0.0.2:4000", "172.16.0.1:1", "172.31.255.255:65535", "192.168.1.5:47911",
                "100.64.0.1:2121", "100.127.255.254:2121", "[fd00::1]:47911", "[fc12:3456::9]:80",
                "[fd8f:1d2c:aa00::7]:2121")) {
            assertTrue(ok, FipsSignerLink.isMeshHostPort(ok))
            assertNotNull(ok, FipsSignerLink.parse("bunker://$signer?fips=$node&fips_addr=${java.net.URLEncoder.encode(ok, "UTF-8")}"))
        }
        for (bad in listOf("1.2.3.4:2121", "8.8.8.8:53", "172.32.0.1:1", "172.15.0.1:1", "100.128.0.1:1", "100.63.0.1:1",
                "127.0.0.1:2121", "169.254.1.1:2121", "0.0.0.0:1", "255.255.255.255:1",
                "[::1]:2121", "[fe80::1]:2121", "[fd00::1%en0]:80", "[dead]:80", "[]:80", "[2001:db8::1]:2121", "[::ffff:10.0.0.1]:2121", "[fd00::1%eth0]:1",
                "relay.example.com:2121", "localhost:2121", "box.fips:2121", "10.0.0.2", "10.0.0.2:0",
                "10.0.0.2:65536", "10.0.0.2:+80", "fd00::1:2121", "[10.0.0.2]:1", "10.0.0.2.:1", "010.0.0.2:1")) {
            assertFalse(bad, FipsSignerLink.isMeshHostPort(bad))
            assertNull(bad, FipsSignerLink.parse("bunker://$signer?fips=$node&fips_addr=${java.net.URLEncoder.encode(bad, "UTF-8")}&fips_port=4846"))
        }
    }

    @Test
    fun atMostFourAddresses() {
        val four = (1..4).joinToString("&") { "fips_addr=10.0.0.$it:4000" }
        assertEquals(4, FipsSignerLink.parse("bunker://$signer?fips=$node&$four")!!.addrs.size)
        assertNull(FipsSignerLink.parse("bunker://$signer?fips=$node&$four&fips_addr=10.0.0.9:4000"))
    }

    /** N6: a link that names a FIPS part but does not parse is refused, never dialed at its relay=. */
    @Test
    fun aBrokenFipsLinkIsRefusedNotSentToItsRelay() {
        val broken = listOf(
            "bunker://$signer?relay=wss://r.example&fips=$node&fips_port=0",
            "bunker://$signer?relay=wss://r.example&fips=npub1short&fips_port=4846",
            "bunker://$signer?relay=wss://r.example&%66ips=$node",
            "bunker://$signer?relay=wss://r.example&FIPS_ADDR=1.2.3.4:1",
            "bunker://$signer?relay=wss://r.example&fips=$node&fips_addr=8.8.8.8:53",
        )
        for (link in broken) {
            assertTrue(link, FipsSignerLink.namesFips(link))
            assertNull(link, FipsSignerLink.parse(link))
            try {
                FipsSignerLink.goLink(link)
                throw AssertionError("goLink handed a broken FIPS link on: $link")
            } catch (_: FipsSignerLink.Failure) {
            }
            assertTrue(link, IdentityInput.parse(link) is IdentityInput.Unrecognised)
        }
        // A relay link is untouched, a "fips" value is not a fips key.
        val relay = "bunker://$signer?relay=wss://fips.example&secret=fips"
        assertFalse(FipsSignerLink.namesFips(relay))
        assertEquals(relay, FipsSignerLink.goLink(relay).link)
        assertTrue(IdentityInput.parse(relay) is IdentityInput.RemoteSigner)
    }
}
