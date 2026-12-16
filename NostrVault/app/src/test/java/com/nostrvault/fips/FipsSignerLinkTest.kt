package com.nostrvault.fips

import com.nostrvault.setup.IdentityInput
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** FIPS signer links (Clave FIPS): no relay, a node npub and UDP addresses. Twin of BunkerURIFipsTests.swift. */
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
        assertTrue(out.endsWith("&secret=s1"))
        assertFalse(out.contains("fips"))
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
}
