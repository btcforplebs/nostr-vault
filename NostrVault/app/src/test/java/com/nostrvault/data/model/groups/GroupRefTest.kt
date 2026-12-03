package com.nostrvault.data.model.groups

import com.nostrvault.data.model.groups.GroupRef.ParseError
import com.nostrvault.data.model.groups.GroupRef.Parsed
import org.junit.Assert.assertEquals
import org.junit.Test

/** Every way a NIP-29 group reaches the app goes through one parser, with one set of refusals (Apple GroupRefTests). */
class GroupRefTest {
    private fun naddr(kind: Int, d: String, relays: List<String>, pubkey: String = "c".repeat(64)): String {
        val out = java.io.ByteArrayOutputStream()
        fun tlv(type: Int, bytes: ByteArray) { out.write(type); out.write(bytes.size); out.write(bytes) }
        tlv(0, d.toByteArray())
        relays.forEach { tlv(1, it.toByteArray()) }
        tlv(2, pubkey.chunked(2).map { it.toInt(16).toByte() }.toByteArray())
        tlv(3, byteArrayOf((kind shr 24).toByte(), (kind shr 16).toByte(), (kind shr 8).toByte(), kind.toByte()))
        return Bech32Tlv.encode("naddr", out.toByteArray())
    }

    private fun refused(e: ParseError) = Parsed.Refused(e)
    private fun ok(relay: String, id: String) = Parsed.Ok(GroupRef(relay, id))

    @Test fun hostQuoteIdAssumesWss() {
        val ref = GroupRef.parse("  spatia-arcana.com'greytriathoughd \n").refOrNull()!!
        assertEquals("wss://spatia-arcana.com", ref.relayUrl)
        assertEquals("greytriathoughd", ref.groupId)
        assertEquals("spatia-arcana.com'greytriathoughd", ref.canonicalId)
    }

    @Test fun naddrOfKind39000UsesItsRelayHint() {
        val code = naddr(39000, "studygroup1", listOf("wss://Groups.Example.com/", "wss://second.example.com"))
        assertEquals(ok("wss://groups.example.com", "studygroup1"), GroupRef.parse(code))
        assertEquals("studygroup1", GroupRef.parse("nostr:$code").refOrNull()?.groupId)
        assertEquals("studygroup1", GroupRef.parse(code.uppercase()).refOrNull()?.groupId)
    }

    @Test fun naddrOfAnotherKindOrWithoutRelayOrBadChecksumIsRefused() {
        assertEquals(refused(ParseError.NOT_A_GROUP), GroupRef.parse(naddr(30023, "x", listOf("wss://a.com"))))
        assertEquals(refused(ParseError.NO_RELAY), GroupRef.parse(naddr(39000, "x", emptyList())))
        val code = naddr(39000, "x", listOf("wss://a.com"))
        val broken = code.dropLast(1) + (if (code.last() == 'q') 'p' else 'q')
        assertEquals(refused(ParseError.NOT_A_GROUP), GroupRef.parse(broken))
    }

    @Test fun relayAndIdTypedApart() {
        val ref = GroupRef.make("wss://relay.example.com:4443/groups/", "_").refOrNull()!!
        assertEquals("wss://relay.example.com:4443/groups", ref.relayUrl)
        assertEquals("relay.example.com:4443", ref.host)
    }

    @Test fun meshAndFipsRelaysAreRefused() {
        assertEquals(refused(ParseError.MESH_RELAY), GroupRef.parse("abc.fips'g"))
        assertEquals(refused(ParseError.MESH_RELAY), GroupRef.make("wss://npub1xyz.FIPS.", "g"))
        assertEquals(refused(ParseError.MESH_RELAY), GroupRef.make("fipsmesh://abc/", "g"))
        assertEquals(refused(ParseError.MESH_RELAY), GroupRef.make("nvfips://abc", "g"))
        assertEquals(refused(ParseError.MESH_RELAY), GroupRef.parse(naddr(39000, "g", listOf("wss://n.fips"))))
    }

    @Test fun unencryptedRelayOnlyOnLoopbackAndOnlyWhenAllowed() {
        assertEquals(refused(ParseError.INSECURE_RELAY), GroupRef.make("ws://relay.example.com", "g", allowLoopbackWs = true))
        assertEquals(refused(ParseError.LOOPBACK_RELAY), GroupRef.make("ws://127.0.0.1:7447", "g"))
        assertEquals(refused(ParseError.LOOPBACK_RELAY), GroupRef.make("wss://localhost:3355", "g"))
        assertEquals(refused(ParseError.LOOPBACK_RELAY), GroupRef.make("wss://[::1]", "g"))
        assertEquals(refused(ParseError.LOOPBACK_RELAY), GroupRef.make("wss://0.0.0.0", "g"))
        assertEquals(refused(ParseError.LOOPBACK_RELAY), GroupRef.parse("127.0.0.1'g"))
        assertEquals("wss://[2001:db8::1]:443", GroupRef.make("wss://[2001:db8::1]:443/", "g").refOrNull()?.relayUrl)
        assertEquals("ws://127.0.0.1:7447", GroupRef.make("ws://127.0.0.1:7447", "g", allowLoopbackWs = true).refOrNull()?.relayUrl)
        assertEquals(refused(ParseError.BAD_RELAY), GroupRef.make("https://relay.example.com", "g"))
    }

    @Test fun badRelaysAndIds() {
        assertEquals(refused(ParseError.BAD_RELAY), GroupRef.make("wss://user:pw@relay.example.com", "g"))
        assertEquals(refused(ParseError.BAD_RELAY), GroupRef.make("wss://relay.example.com?x=1", "g"))
        assertEquals(refused(ParseError.BAD_RELAY), GroupRef.make("wss://relay.example.com#x", "g"))
        assertEquals(refused(ParseError.BAD_RELAY), GroupRef.make("not a url", "g"))
        assertEquals(refused(ParseError.BAD_RELAY), GroupRef.make("relay.example.com", "g"))
        assertEquals(refused(ParseError.BAD_ID), GroupRef.make("wss://relay.example.com", "bad id"))
        assertEquals(refused(ParseError.BAD_ID), GroupRef.make("wss://relay.example.com", ""))
        assertEquals(refused(ParseError.BAD_ID), GroupRef.make("wss://relay.example.com", "a".repeat(129)))
        assertEquals(refused(ParseError.NOT_A_GROUP), GroupRef.parse("no quote here"))
        assertEquals(refused(ParseError.NOT_A_GROUP), GroupRef.parse("host'a'b"))
    }

    @Test fun sameGroupFromDifferentSpellingsIsOneRef() {
        val a = GroupRef.parse("Relay.Example.com'g").refOrNull()!!
        val b = GroupRef.make("WSS://relay.example.com/", "g").refOrNull()!!
        assertEquals(a, b)
        assertEquals(1, setOf(a, b).size)
    }
}
