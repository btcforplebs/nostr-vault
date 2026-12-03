package com.nostrvault.service.groups

import com.nostrvault.data.model.groups.GroupRef
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.util.Base64

/**
 * The voice room pass request (group audio G4): signed as the account only,
 * checked before it leaves, and the relay's answer read. Runs against a local
 * HTTP server standing in for the relay's well-known endpoint (the debug
 * loopback path, `ws://127.0.0.1` → `http://127.0.0.1`).
 */
class GroupVoiceTokenTest {
    private val me = "c".repeat(64)
    private val meshKey = "d".repeat(64)
    private val now = 1_800_000_000L
    private lateinit var server: MockWebServer
    private lateinit var ref: GroupRef

    @Before fun setUp() {
        server = MockWebServer()
        server.start(java.net.InetAddress.getByName("127.0.0.1"), 0)
        ref = GroupRef("ws://127.0.0.1:${server.port}", "Tnq7x2ZTgrPZWFrC")
    }

    @After fun tearDown() = server.shutdown()

    private fun signedJson(pubkey: String, tags: List<List<String>>, createdAt: Long = now) = buildJsonObject {
        put("id", "e".repeat(64)); put("pubkey", pubkey); put("created_at", createdAt); put("kind", 27235)
        put("tags", buildJsonArray { tags.forEach { t -> add(buildJsonArray { t.forEach { add(kotlinx.serialization.json.JsonPrimitive(it)) } }) } })
        put("content", ""); put("sig", "f".repeat(128))
    }.toString()

    private fun client(signer: String = me, createdAt: Long = now) = GroupVoiceToken(null).also { t ->
        t.sign = { _, tags -> signedJson(signer, tags, createdAt) }
        t.verify = { true }
        t.nowSeconds = { now }
    }

    private fun jwt(sub: String, canPublish: Boolean): String {
        val payload = """{"sub":"$sub","video":{"roomJoin":true,"canPublish":$canPublish}}"""
        return "h." + Base64.getUrlEncoder().withoutPadding().encodeToString(payload.toByteArray()) + ".s"
    }

    @Test fun accountSignedRequestGetsAPass() = runTest {
        val token = jwt("$me:0n", canPublish = false)
        server.enqueue(MockResponse().setBody("""{"server_url":"ws://127.0.0.1:7880","participant_token":"$token"}"""))
        val out = client().fetch(ref, me, allowLoopbackWs = true)
        val creds = (out as GroupVoiceToken.Outcome.Ok).credentials
        assertEquals(false, creds.canPublish)
        assertEquals("ws://127.0.0.1:7880", creds.serverUrl)
        val req = server.takeRequest()
        assertEquals("GET", req.method)
        assertEquals("/.well-known/nip29/livekit/Tnq7x2ZTgrPZWFrC", req.path)
        val header = req.getHeader("Authorization")!!
        assertTrue(header.startsWith("Nostr "))
        val sent = String(Base64.getDecoder().decode(header.removePrefix("Nostr ")))
        assertTrue(sent.contains("\"u\",\"http://127.0.0.1:${server.port}/.well-known/nip29/livekit/Tnq7x2ZTgrPZWFrC\""))
    }

    @Test fun meshKeySignatureNeverLeavesTheApp() = runTest {
        val out = client(signer = meshKey).fetch(ref, me, allowLoopbackWs = true)
        assertEquals(GroupVoiceToken.Outcome.Failed(GroupVoiceToken.NOT_SIGNED), out)
        assertEquals(0, server.requestCount)
    }

    @Test fun staleSignatureNeverLeavesTheApp() = runTest {
        val out = client(createdAt = now - 120).fetch(ref, me, allowLoopbackWs = true)
        assertEquals(GroupVoiceToken.Outcome.Failed(GroupVoiceToken.NOT_SIGNED), out)
        assertEquals(0, server.requestCount)
    }

    @Test fun refusalCarriesTheRelaysWords() = runTest {
        server.enqueue(MockResponse().setResponseCode(403).setBody("not allowed to access livekit for this group"))
        val out = client().fetch(ref, me, allowLoopbackWs = true)
        assertEquals(GroupVoiceToken.Outcome.Failed("Not allowed to access livekit for this group"), out)
    }

    @Test fun noAccountNoRequest() = runTest {
        assertEquals(GroupVoiceToken.Outcome.Failed(GroupVoiceToken.NO_ACCOUNT), client().fetch(ref, "", allowLoopbackWs = true))
        assertEquals(0, server.requestCount)
    }
}
