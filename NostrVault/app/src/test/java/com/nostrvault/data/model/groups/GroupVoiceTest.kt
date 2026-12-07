package com.nostrvault.data.model.groups

import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Base64

/**
 * NIP-29 voice rooms (group audio G4 model): the relay's word on who has a
 * room and who is in it, the NIP-98 token request, and the token answer, shaped
 * like pyramid's groups/livekit.go and Nostrord's LiveKitTokenClient.kt.
 * Mirrors the Apple GroupVoiceTests case for case.
 */
class GroupVoiceTest {
    private val relayKey = "a".repeat(64)
    private val stranger = "b".repeat(64)
    private val me = "c".repeat(64)
    private val meshKey = "d".repeat(64)
    private val ref = GroupRef("wss://pyramid.example/groups", "Tnq7x2ZTgrPZWFrC")
    private val now = 1_800_000_000L

    private fun event(kind: Int, pubkey: String, tags: List<List<String>>, createdAt: Long = 1) =
        GroupWireEvent.of("e".repeat(64), pubkey, createdAt, kind, tags, "")

    private fun jwt(sub: String, canPublish: Boolean? = null): String {
        val payload = buildJsonObject {
            put("sub", sub)
            putJsonObject("video") {
                put("roomJoin", true)
                if (canPublish != null) put("canPublish", canPublish)
            }
        }.toString()
        val b64 = Base64.getUrlEncoder().withoutPadding().encodeToString(payload.toByteArray())
        return "eyJhbGciOiJIUzI1NiJ9.$b64.sig"
    }

    private fun ok(r: GroupVoice.TokenResult) = (r as GroupVoice.TokenResult.Ok).credentials
    private val bad = GroupVoice.TokenResult.Failed(GroupVoice.TokenError.BadResponse)

    // ── 39000 ──

    @Test fun livekitTagMeansARoom() {
        val e = event(39000, relayKey, listOf(listOf("d", ref.groupId), listOf("name", "runners"), listOf("livekit")))
        val s = GroupVoice.support(e, ref, relayKey)
        assertEquals(GroupVoiceSupport(true, null), s)
        assertEquals(false, s?.isVoiceOnly)
    }

    @Test fun noLivekitTagMeansNoRoom() {
        val e = event(39000, relayKey, listOf(listOf("d", ref.groupId), listOf("name", "chat")))
        assertEquals(false, GroupVoice.support(e, ref, relayKey)?.hasRoom)
    }

    @Test fun emptySupportedKindsIsVoiceOnly() {
        val e = event(39000, relayKey, listOf(listOf("d", ref.groupId), listOf("livekit"), listOf("supported_kinds")))
        val s = GroupVoice.support(e, ref, relayKey)
        assertEquals(emptyList<Int>(), s?.supportedKinds)
        assertEquals(true, s?.isVoiceOnly)
    }

    @Test fun supportedKindsListed() {
        val e = event(39000, relayKey, listOf(listOf("d", ref.groupId), listOf("supported_kinds", "9", " 11", "x")))
        val s = GroupVoice.support(e, ref, relayKey)
        assertEquals(listOf(9, 11), s?.supportedKinds)
        assertEquals(false, s?.isVoiceOnly)
    }

    @Test fun metadataNotSignedByTheRelayIsIgnored() {
        val e = event(39000, stranger, listOf(listOf("d", ref.groupId), listOf("livekit")))
        assertNull(GroupVoice.support(e, ref, relayKey))
        assertNull(GroupVoice.support(e, ref, null))
        assertNull(GroupVoice.support(e, ref, ""))
        val signed = event(39000, relayKey, listOf(listOf("d", ref.groupId), listOf("livekit")))
        assertNull("key not known yet: wait, don't show", GroupVoice.support(signed, ref, null))
        assertNull("relay gives no key: never trusted", GroupVoice.support(signed, ref, ""))
    }

    @Test fun metadataOfAnotherGroupIsIgnored() {
        val e = event(39000, relayKey, listOf(listOf("d", "other"), listOf("livekit")))
        assertNull(GroupVoice.support(e, ref, relayKey))
    }

    // ── 39004 ──

    @Test fun participantsAreLowercaseHexOnceEach() {
        val upper = "F".repeat(64)
        val e = event(39004, relayKey, listOf(
            listOf("d", ref.groupId), listOf("participant", me), listOf("participant", upper), listOf("participant", me),
            listOf("participant", "npub1notahexkey"), listOf("participant"), listOf("p", stranger),
        ))
        assertEquals(listOf(me, "f".repeat(64)), GroupVoice.participants(e, ref, relayKey))
    }

    @Test fun noParticipantTagsIsAnEmptyRoom() {
        val e = event(39004, relayKey, listOf(listOf("d", ref.groupId)))
        assertEquals(emptyList<String>(), GroupVoice.participants(e, ref, relayKey))
    }

    @Test fun participantsNotSignedByTheRelayAreIgnored() {
        val e = event(39004, stranger, listOf(listOf("d", ref.groupId), listOf("participant", stranger)))
        assertNull(GroupVoice.participants(e, ref, relayKey))
        assertNull(GroupVoice.participants(e, ref, ""))
        assertNull(GroupVoice.participants(e, ref, null))
    }

    @Test fun participantsOfAnotherGroupOrKindAreIgnored() {
        val other = event(39004, relayKey, listOf(listOf("d", "other"), listOf("participant", me)))
        assertNull(GroupVoice.participants(other, ref, relayKey))
        val wrongKind = event(39002, relayKey, listOf(listOf("d", ref.groupId), listOf("participant", me)))
        assertNull(GroupVoice.participants(wrongKind, ref, relayKey))
    }

    @Test fun participantsFilterUsesD() {
        val f = GroupVoice.participantsFilter(ref)
        assertEquals(listOf(39004), f["kinds"]!!.jsonArray.map { it.jsonPrimitive.content.toInt() })
        assertEquals(listOf(ref.groupId), f["#d"]!!.jsonArray.map { it.jsonPrimitive.content })
        assertNull(f["#h"])
    }

    @Test fun identityMapsToItsFirst64Characters() {
        assertEquals(me, GroupVoice.pubkeyFromIdentity("$me:x7"))
        assertEquals(me, GroupVoice.pubkeyFromIdentity(me.uppercase() + "ab"))
        assertNull(GroupVoice.pubkeyFromIdentity("alice:x7"))
        assertNull(GroupVoice.pubkeyFromIdentity(me.take(63)))
    }

    @Test fun foregroundServiceHoldsTheMicOnlyWhileItIsOn() {
        assertTrue(GroupVoice.foregroundUsesMicrophone(canPublish = true, muted = false, micAllowed = true))
        assertFalse("muted", GroupVoice.foregroundUsesMicrophone(canPublish = true, muted = true, micAllowed = true))
        assertFalse("listen-only", GroupVoice.foregroundUsesMicrophone(canPublish = false, muted = false, micAllowed = true))
        assertFalse("no permission", GroupVoice.foregroundUsesMicrophone(canPublish = true, muted = false, micAllowed = false))
    }

    // ── URLs ──

    @Test fun tokenAndProbeUrlsAreAtTheHostRoot() {
        assertEquals("https://pyramid.example/.well-known/nip29/livekit", GroupVoice.probeUrl(ref))
        assertEquals("https://pyramid.example/.well-known/nip29/livekit/Tnq7x2ZTgrPZWFrC", GroupVoice.tokenUrl(ref))
        assertEquals(
            "https://relay.example:4443/.well-known/nip29/livekit/g",
            GroupVoice.tokenUrl(GroupRef("wss://relay.example:4443", "g")),
        )
        assertEquals(
            "http://127.0.0.1:7777/.well-known/nip29/livekit",
            GroupVoice.probeUrl(GroupRef("ws://127.0.0.1:7777", "g")),
        )
    }

    @Test fun tokenUrlRefusesABadIdOrScheme() {
        assertNull(GroupVoice.tokenUrl(GroupRef("wss://r.example", "a/../b")))
        assertNull(GroupVoice.tokenUrl(GroupRef("https://r.example", "g")))
    }

    @Test fun probeCountsOnlyNonHtml2xx() {
        assertTrue(GroupVoice.probeSupportsRooms(204, null))
        assertTrue(GroupVoice.probeSupportsRooms(200, "text/plain"))
        assertFalse(GroupVoice.probeSupportsRooms(200, "text/html; charset=utf-8"))
        assertFalse(GroupVoice.probeSupportsRooms(404, null))
    }

    // ── NIP-98 request ──

    @Test fun authTagsAndHeader() {
        val url = GroupVoice.tokenUrl(ref)!!
        assertEquals(listOf(listOf("u", url), listOf("method", "GET")), GroupVoice.authTags(url))
        val json = """{"kind":27235}"""
        val header = GroupVoice.authorizationHeader(json)
        assertTrue(header.startsWith("Nostr "))
        assertEquals(json, String(Base64.getDecoder().decode(header.removePrefix("Nostr "))))
    }

    @Test fun authSignedByTheAccountPasses() {
        val url = GroupVoice.tokenUrl(ref)!!
        val e = event(27235, me, GroupVoice.authTags(url), createdAt = now + 30)
        assertNull(GroupVoice.checkAuth(e, me.uppercase(), url, now))
    }

    @Test fun authSignedByTheMeshKeyIsRefused() {
        val url = GroupVoice.tokenUrl(ref)!!
        val e = event(27235, meshKey, GroupVoice.authTags(url), createdAt = now)
        assertEquals(GroupVoice.AuthRefusal.WRONG_SIGNER, GroupVoice.checkAuth(e, me, url, now))
        assertEquals(GroupVoice.AuthRefusal.WRONG_SIGNER, GroupVoice.checkAuth(e, "", url, now))
    }

    @Test fun authWithWrongKindUrlMethodOrTimeIsRefused() {
        val url = GroupVoice.tokenUrl(ref)!!
        assertEquals(
            GroupVoice.AuthRefusal.WRONG_KIND,
            GroupVoice.checkAuth(event(24242, me, GroupVoice.authTags(url), now), me, url, now),
        )
        val otherUrl = "https://pyramid.example/.well-known/nip29/livekit/other"
        assertEquals(
            GroupVoice.AuthRefusal.WRONG_URL,
            GroupVoice.checkAuth(event(27235, me, GroupVoice.authTags(otherUrl), now), me, url, now),
        )
        assertEquals(
            GroupVoice.AuthRefusal.WRONG_URL,
            GroupVoice.checkAuth(event(27235, me, listOf(listOf("u", url), listOf("method", "POST")), now), me, url, now),
        )
        assertEquals(
            GroupVoice.AuthRefusal.STALE,
            GroupVoice.checkAuth(event(27235, me, GroupVoice.authTags(url), now - 61), me, url, now),
        )
    }

    // ── Token response ──

    private fun body(vararg pairs: Pair<String, String>) =
        buildJsonObject { pairs.forEach { (k, v) -> put(k, JsonPrimitive(v)) } }.toString()

    @Test fun pyramidResponseIsAFullPass() {
        val token = jwt("$me:Qx")
        val r = GroupVoice.credentials(200, body("server_url" to "wss://livekit.pyramid.example", "participant_token" to token), me)
        assertEquals(GroupVoice.Credentials("wss://livekit.pyramid.example", token, "$me:Qx", true), ok(r))
    }

    @Test fun listenOnlyPassIsFlagged() {
        val token = jwt(me + "zz", canPublish = false)
        val c = ok(GroupVoice.credentials(200, body("url" to "https://lk.example/", "token" to token), me))
        assertFalse(c.canPublish)
        assertEquals("https becomes wss, trailing slash dropped", "wss://lk.example", c.serverUrl)
    }

    @Test fun serverUrlCamelCaseIsAccepted() {
        val c = ok(GroupVoice.credentials(200, body("serverUrl" to "wss://lk.example", "token" to jwt(me)), me))
        assertEquals("wss://lk.example", c.serverUrl)
    }

    @Test fun passForSomeoneElseIsRefused() {
        val r = GroupVoice.credentials(200, body("server_url" to "wss://lk.example", "participant_token" to jwt("$stranger:ab")), me)
        assertEquals(bad, r)
    }

    @Test fun unsafeServerUrlIsRefused() {
        val token = jwt(me)
        for (server in listOf("ws://lk.example", "wss://127.0.0.1:7880", "wss://abc.fips", "http://lk.example", "not a url")) {
            assertEquals(server, bad, GroupVoice.credentials(200, body("server_url" to server, "participant_token" to token), me))
        }
        val debug = GroupVoice.credentials(200, body("server_url" to "ws://127.0.0.1:7880", "participant_token" to token), me, allowLoopbackWs = true)
        assertEquals("ws://127.0.0.1:7880", ok(debug).serverUrl)
    }

    @Test fun missingFieldsOrBadJwtAreBadResponses() {
        assertEquals(bad, GroupVoice.credentials(200, body("server_url" to "wss://lk.example"), me))
        assertEquals(bad, GroupVoice.credentials(200, body("server_url" to "wss://lk.example", "participant_token" to "nope"), me))
        assertEquals(bad, GroupVoice.credentials(200, "<html>", me))
    }

    @Test fun refusalsKeepTheRelaysWords() {
        assertEquals(
            GroupVoice.TokenResult.Failed(GroupVoice.TokenError.Refused("Not allowed to access livekit for this group")),
            GroupVoice.credentials(403, "not allowed to access livekit for this group", me),
        )
        assertEquals(
            GroupVoice.TokenResult.Failed(GroupVoice.TokenError.Refused("The relay turned it down.")),
            GroupVoice.credentials(403, "<!DOCTYPE html><html>nope</html>", me),
        )
        assertEquals(
            GroupVoice.TokenResult.Failed(GroupVoice.TokenError.AuthRejected("Invalid signature")),
            GroupVoice.credentials(401, "invalid signature", me),
        )
        assertEquals(GroupVoice.TokenResult.Failed(GroupVoice.TokenError.NoGroup), GroupVoice.credentials(404, "", me))
        assertEquals(GroupVoice.TokenResult.Failed(GroupVoice.TokenError.Server(502)), GroupVoice.credentials(502, "", me))
    }

    // ── Hardening: audio only, and a muted mic is stopped ──

    @Test fun onlyAudioIsSubscribed() {
        assertTrue(GroupVoice.subscribes(io.livekit.android.room.track.Track.Kind.AUDIO))
        assertFalse(GroupVoice.subscribes(io.livekit.android.room.track.Track.Kind.VIDEO))
        val service = java.io.File("src/main/java/com/nostrvault/service/groups/GroupVoiceService.kt").readText()
        assertTrue("no auto subscribe", "ConnectOptions(autoSubscribe = false)" in service)
    }

    @Test fun muteUnpublishesAndStopsTheMicTrack() {
        val service = java.io.File("src/main/java/com/nostrvault/service/groups/GroupVoiceService.kt").readText()
        val setMuted = service.substringAfter("fun setMuted(").substringBefore("fun leave()")
        assertTrue("mute goes through stopMic", Regex("""if \(muted\) stopMic\(r\)""").containsMatchIn(setMuted))
        assertTrue("stopMic unpublishes with stop", Regex("""unpublishTrack\(track, true\)""").containsMatchIn(service.substringAfter("fun stopMic(")))
    }

    // ── Hardening: names and share tokens ──

    @Test fun groupNamesAreCappedAndStripped() {
        assertEquals("Study", GroupInfo.cleanName("  Stu\u0000dy\n\u202E "))
        assertEquals(100, GroupInfo.cleanName("x".repeat(500)).length)
        assertEquals("", GroupInfo.cleanName(null))
        val list = GroupList10009.entries(listOf(listOf("group", "g1", "wss://r.example.com", "a\u202Eb" + "y".repeat(200))))
        assertEquals(100, list.single().name!!.length)
        assertFalse(list.single().name!!.contains('\u202E'))
    }

    @Test fun shareTokensKeepTheRelayPath() {
        val root = GroupRef("wss://groups.example.com", "g1")
        val pathA = GroupRef("wss://host.example.com/a", "g1")
        val pathB = GroupRef("wss://host.example.com/b", "g1")
        assertEquals("groups.example.com'g1", root.shareId)
        assertEquals("wss://host.example.com/a'g1", pathA.shareId)
        assertFalse(pathA.shareId == pathB.shareId)
        assertEquals(pathA, GroupRef.parse(pathA.shareId).refOrNull())
        assertTrue(GroupLink.shareText("G", pathA).lines().contains("wss://host.example.com/a'g1"))
        val web = GroupLink.webLink(pathA)
        assertEquals(pathA, GroupRef.parse(GroupLink.fromWebLink(web)!!.ref).refOrNull())
    }
}
