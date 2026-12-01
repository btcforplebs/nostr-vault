package com.nostrvault.service.calls

import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Base64

/** NIP-AC (#2301) event structure E1-E18 and gift wrap round trips W1-W17 (crypto faked: the Go library isn't in JVM tests). */
class NipAcEventTest {

    private fun names(tags: List<List<String>>) = tags.map { it[0] }

    @Test fun `E1-E6 tags per kind`() {
        val offer = NipAcEvent.tags(NipAcKind.OFFER, ALICE, CALL, CallType.VIDEO)
        assertEquals(listOf("p", "call-id", "call-type", "alt"), names(offer))
        assertEquals(listOf("call-type", "video"), offer[2])
        for (k in NipAcKind.entries - NipAcKind.OFFER) {
            val t = NipAcEvent.tags(k, ALICE, CALL, CallType.VIDEO)
            assertEquals(k.name, listOf("p", "call-id", "alt"), names(t)) // E2: no call-type on an answer
            assertEquals(listOf("p", ALICE), t[0])
        }
    }

    @Test fun `fips tag only on offer and answer`() {
        val f = FipsCallTag("npub1dev", "sig")
        assertTrue("fips" in names(NipAcEvent.tags(NipAcKind.OFFER, ALICE, CALL, CallType.VOICE, f)))
        assertTrue("fips" in names(NipAcEvent.tags(NipAcKind.ANSWER, ALICE, CALL, fips = f)))
        assertTrue("fips" !in names(NipAcEvent.tags(NipAcKind.ICE, ALICE, CALL, fips = f)))
    }

    private fun event(kind: Int, tags: List<List<String>>, content: String = "c", pubkey: String = ALICE) = buildJsonObject {
        put("id", "e".repeat(64)); put("pubkey", pubkey); put("created_at", NOW); put("kind", kind); put("content", content)
        put("tags", buildJsonArray { tags.forEach { t -> add(buildJsonArray { t.forEach { add(kotlinx.serialization.json.JsonPrimitive(it)) } }) } })
        put("sig", "s")
    }

    @Test fun `parse reads an offer and refuses malformed ones`() {
        val ok = NipAcEvent.parse(event(25050, NipAcEvent.tags(NipAcKind.OFFER, ME, CALL, CallType.VIDEO)))!!
        assertEquals(NipAcKind.OFFER, ok.kind); assertEquals(CallType.VIDEO, ok.callType); assertEquals(listOf(ME), ok.recipients)
        assertNull(NipAcEvent.parse(event(25050, listOf(listOf("p", ME), listOf("call-id", CALL))))) // no call-type
        assertNull(NipAcEvent.parse(event(25053, listOf(listOf("call-id", CALL))))) // no p
        assertNull(NipAcEvent.parse(event(25053, listOf(listOf("p", ME))))) // no call-id
        assertNull(NipAcEvent.parse(event(1, NipAcEvent.tags(NipAcKind.HANGUP, ME, CALL))))
        assertNull(NipAcEvent.parse(event(25053, NipAcEvent.tags(NipAcKind.HANGUP, ME, CALL), pubkey = "nothex")))
    }

    @Test fun `E10 E16 single p is not a group, several is`() {
        assertTrue(!NipAcEvent.parse(event(25053, NipAcEvent.tags(NipAcKind.HANGUP, ME, CALL)))!!.isGroup)
        val group = event(25053, listOf(listOf("p", ME), listOf("p", CAROL), listOf("call-id", CALL)))
        assertTrue(NipAcEvent.parse(group)!!.isGroup)
    }

    @Test fun `E17 E18 candidate JSON round trips with quotes and backslashes`() {
        val c = IceCandidate("candidate:1 1 udp 1 8.8.4.4 1 typ srflx \"q\" \\b", "0", 0)
        val json = NipAcEvent.candidateContent(c)
        assertEquals(c, NipAcEvent.parseCandidate(json))
        assertNull(NipAcEvent.parseCandidate("not json"))
    }

    // ── Wraps with a fake, recipient-bound "encryption" ─────────────────────

    /** "Encrypts" to a recipient by prefixing it; only that recipient's crypto opens it. Signatures: "ok" or not. */
    private class FakeCrypto(val me: String) : CallCrypto {
        var n = 0
        override suspend fun signInner(kind: Int, content: String, tags: List<List<String>>, userInitiated: Boolean): String =
            buildJsonObject {
                put("id", "%064x".format(++n)); put("pubkey", me); put("created_at", NOW); put("kind", kind); put("content", content)
                put("tags", buildJsonArray { tags.forEach { t -> add(buildJsonArray { t.forEach { add(kotlinx.serialization.json.JsonPrimitive(it)) } }) } })
                put("sig", "ok")
            }.toString()

        override fun wrap(innerJson: String, recipient: String): String = buildJsonObject {
            put("id", "%064x".format(++n + 1000)); put("pubkey", "ephemeral-$n"); put("created_at", NOW); put("kind", 21059)
            put("content", recipient + ":" + Base64.getEncoder().encodeToString(innerJson.toByteArray()))
            put("tags", buildJsonArray { add(buildJsonArray { add(kotlinx.serialization.json.JsonPrimitive("p")); add(kotlinx.serialization.json.JsonPrimitive(recipient)) }) })
            put("sig", "ok")
        }.toString()

        override suspend fun unwrapContent(content: String, wrapPubkey: String): String? {
            val (to, body) = content.split(":", limit = 2)
            return if (to == me) String(Base64.getDecoder().decode(body)) else null
        }

        override fun verify(event: JsonObject): Boolean = event["sig"]?.jsonPrimitive?.contentOrNull == "ok"
    }

    private fun obj(s: String) = Json.parseToJsonElement(s).jsonObject

    @Test fun `W1 W3-W7 W16 each kind round trips with content intact`() = runTest {
        val alice = FakeCrypto(ALICE); val me = FakeCrypto(ME)
        val sdp = "v=0\r\na=fingerprint:sha-256 AB/CD==\r\n"
        for (k in NipAcKind.entries) {
            val content = if (k == NipAcKind.ICE) NipAcEvent.candidateContent(cand("8.8.4.4", "srflx")) else sdp
            val wrap = CallWrap.build(alice, k, ME, CALL, content, CallType.VOICE)!!.getValue(ME)
            val s = CallWrap.unwrap(me, obj(wrap), ME)!!
            assertEquals(k, s.kind); assertEquals(content, s.content); assertEquals(ALICE, s.sender); assertEquals(CALL, s.callId)
        }
    }

    @Test fun `W2 a third party cannot open it`() = runTest {
        val wrap = CallWrap.build(FakeCrypto(ALICE), NipAcKind.OFFER, ME, CALL, "sdp", CallType.VOICE)!!.getValue(ME)
        assertNull(CallWrap.unwrap(FakeCrypto(CAROL), obj(wrap), CAROL)) // not p-tagged to Carol
    }

    @Test fun `W13 W14 wrap key is not the sender's and differs per wrap`() = runTest {
        val a = FakeCrypto(ALICE)
        val w1 = obj(CallWrap.build(a, NipAcKind.HANGUP, ME, CALL, "")!!.getValue(ME))
        val w2 = obj(CallWrap.build(a, NipAcKind.HANGUP, ME, CALL, "")!!.getValue(ME))
        assertEquals(21059, w1["kind"]!!.jsonPrimitive.content.toInt())
        assertNotEquals(ALICE, w1["pubkey"]!!.jsonPrimitive.content)
        assertNotEquals(w1["pubkey"], w2["pubkey"])
    }

    @Test fun `W15 an inner event with a bad signature is refused`() = runTest {
        val bad = object : CallCrypto by FakeCrypto(ALICE) {
            override suspend fun signInner(kind: Int, content: String, tags: List<List<String>>, userInitiated: Boolean) =
                FakeCrypto(ALICE).signInner(kind, content, tags, userInitiated).replace("\"sig\":\"ok\"", "\"sig\":\"forged\"")
        }
        val wrap = CallWrap.build(bad, NipAcKind.OFFER, ME, CALL, "sdp", CallType.VOICE)!!.getValue(ME)
        assertNull(CallWrap.unwrap(FakeCrypto(ME), obj(wrap), ME))
    }

    @Test fun `W9 answer is signed once and wrapped to the caller and to ourselves`() = runTest {
        val me = FakeCrypto(ME)
        val wraps = CallWrap.build(me, NipAcKind.ANSWER, ALICE, CALL, "ans", wrapFor = listOf(ALICE, ME))!!
        val toAlice = CallWrap.unwrap(FakeCrypto(ALICE), obj(wraps.getValue(ALICE)), ALICE)!!
        val toMe = CallWrap.unwrap(me, obj(wraps.getValue(ME)), ME)!!
        assertEquals(toAlice.id, toMe.id) // the same inner event
        assertEquals(listOf(ALICE), toMe.recipients)
        assertEquals(1, me.n - 2) // one signature, two wraps
    }

    @Test fun `a signer that refuses gives no wrap`() = runTest {
        val refusing = object : CallCrypto by FakeCrypto(ALICE) {
            override suspend fun signInner(kind: Int, content: String, tags: List<List<String>>, userInitiated: Boolean): String? = null
        }
        assertNull(CallWrap.build(refusing, NipAcKind.OFFER, ME, CALL, "sdp", CallType.VOICE))
    }
}
