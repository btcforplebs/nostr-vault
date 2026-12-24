package com.nostrvault.data.model

import com.nostrvault.util.Bip340
import com.nostrvault.util.TestSecp256k1
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.security.MessageDigest

/** Who a live stream shows as live, over the cases web and the apps share. Web twin: test/live-host.test.mjs. */
class LiveHostTest {
    private val files = listOf("live-host-cases.json" to 23, "live-service-cases.json" to 4)
    private val now = 1_900_000_000L

    // Made-up people, with keys to sign as.
    private val secrets = listOf("a", "b", "c").associate { TestSecp256k1.xOnly(it.repeat(64)) to it.repeat(64) }
    private val a = secrets.keys.elementAt(0)
    private val b = secrets.keys.elementAt(1)
    private val c = secrets.keys.elementAt(2)

    private fun bytes(hex: String) = hex.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
    private fun sha256(text: String) = MessageDigest.getInstance("SHA-256").digest(text.toByteArray())
    private fun hex(b: ByteArray) = b.joinToString("") { "%02x".format(it) }

    /** What the native library checks: the id is the event's hash, and the signature is over it. */
    private fun verify(event: JsonObject): Boolean {
        val id = event["id"]!!.jsonPrimitive.content
        val hashed = JsonArray(listOf(JsonPrimitive(0)) + listOf("pubkey", "created_at", "kind", "tags", "content").map { event[it]!! })
        val hash = sha256(hashed.toString())
        return hex(hash) == id &&
            Bip340.verify(bytes(event["sig"]!!.jsonPrimitive.content), hash, bytes(event["pubkey"]!!.jsonPrimitive.content))
    }

    private fun signAs(by: String, vararg people: List<String>, kind: Int = LiveStream.KIND): JsonObject {
        val tags = listOf(
            listOf("d", "show"), listOf("status", "live"), listOf("streaming", "https://cdn.example/live.m3u8"), *people,
        )
        val fields = linkedMapOf<String, JsonElement>(
            "pubkey" to JsonPrimitive(by), "created_at" to JsonPrimitive(now - 60), "kind" to JsonPrimitive(kind),
            "tags" to JsonArray(tags.map { t -> JsonArray(t.map(::JsonPrimitive)) }), "content" to JsonPrimitive(""),
        )
        val hash = sha256(JsonArray(listOf(JsonPrimitive(0)) + fields.values).toString())
        fields["id"] = JsonPrimitive(hex(hash))
        fields["sig"] = JsonPrimitive(TestSecp256k1.sign(secrets[by]!!, hash))
        return JsonObject(fields)
    }

    private fun proof(by: String, signer: String, d: String) = TestSecp256k1.sign(secrets[by]!!, sha256("30311:$signer:$d"))

    @Test fun `the shared cases`() {
        val cases = files.flatMap { (name, count) ->
            Json.parseToJsonElement(File("../../web-vault/test/$name").readText()).jsonObject["cases"]!!.jsonArray
                .map { it.jsonObject }.also { assertEquals(name, count, it.size) }
        }
        for (case in cases) {
            val name = case["name"]!!.jsonPrimitive.content
            val host = case["host"]!!.jsonPrimitive.contentOrNull
            val event = case["event"]!!.jsonObject
            assertEquals(name, host, LiveHost.stream(event, ::verify)?.hostPubkey)
            assertEquals("$name, asked again", host, LiveHost.stream(event, ::verify)?.hostPubkey)
        }
    }

    @Test fun `the known services, by key`() {
        assertEquals(listOf("zap.stream", "shosho.live", "streamroad.money", "letsfo.com"), LiveHost.SERVICES.values.toList())
    }

    @Test fun `only a kind 30311 event with a good signature and plain tags goes in a list`() {
        assertNotNull(LiveHost.stream(signAs(a), ::verify))
        assertNull(LiveHost.stream(signAs(a, kind = 30312), ::verify))
        assertNull(LiveHost.stream(JsonObject(signAs(a) + ("sig" to JsonPrimitive("0".repeat(128)))), ::verify))
        val oddTag = JsonArray(listOf(JsonArray(listOf(JsonPrimitive("p"), JsonNull, JsonPrimitive(a), JsonPrimitive("host")))))
        assertNull(LiveHost.stream(JsonObject(signAs(a) + ("tags" to oddTag))) { true })
        // With no native library loaded, nothing passes.
        assertNull(LiveHost.stream(signAs(b)))
    }

    @Test fun `the lists show the stream under who counts, and keep who it names for blocking`() {
        val s = LiveHost.stream(signAs(c, listOf("p", a, "", "Host")), ::verify)!!
        assertEquals(listOf(c, c, a), listOf(s.authorPubkey, s.hostPubkey, s.namedHost))
        for (who in listOf(a, c)) assertTrue(s.isBlocked(setOf(who)))
        assertFalse(s.isBlocked(setOf(b)))
    }

    @Test fun `someone else's stream brings nobody in, their proof does`() {
        val claim = LiveHost.stream(signAs(c, listOf("p", a, "", "Host")), ::verify)!!
        val agreed = LiveHost.stream(signAs(c, listOf("p", a, "", "Host", proof(a, c, "show"))), ::verify)!!
        assertFalse(claim.isOf(setOf(a)))
        assertTrue("you follow who signed it", claim.isOf(setOf(c)))
        assertTrue(agreed.isOf(setOf(a)))
        assertEquals(a, agreed.hostPubkey)
        assertTrue(agreed.isBlocked(setOf(c)))
    }

    @Test fun `an embedded stream still says who it names`() {
        val tags = listOf(listOf("d", "show"), listOf("p", a, "", "Host"))
        assertEquals(a, LiveStream.from(c, now, tags)!!.hostPubkey)
    }

    @Test fun `a look-alike letter in the role is not host`() {
        val service = LiveHost.SERVICES.keys.first()
        assertEquals(a, LiveHost.host(service, listOf(listOf("p", a, "", "HOST"))))
        assertEquals(service, LiveHost.host(service, listOf(listOf("p", a, "", "ho\u017ft"))))
    }
}
