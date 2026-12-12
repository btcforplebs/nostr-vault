package com.nostrvault.data.model.groups

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File

/**
 * The shared NIP-29 fixture (HavenApp/MediaLogicTests/Tests/MediaLogicTests/
 * Fixtures/Groups/nip29_events.json) read the way the Android app reads it.
 * The Apple GroupEventsTests and the web parser test the same file.
 */
class GroupEventsTest {
    private lateinit var fx: JsonObject
    private lateinit var ref: GroupRef
    private lateinit var me: String

    @Before fun setUp() {
        // Gradle runs unit tests from the module dir (NostrVault/app).
        val file = File("../../HavenApp/MediaLogicTests/Tests/MediaLogicTests/Fixtures/Groups/nip29_events.json")
        assertTrue("shared fixture missing at ${file.absolutePath}", file.isFile)
        fx = Json.parseToJsonElement(file.readText()).jsonObject
        ref = GroupRef.make(fx.str("relay"), fx.str("group")).refOrNull()!!
        me = fx.str("me")
    }

    private fun JsonObject.str(key: String) = getValue(key).jsonPrimitive.content
    private fun event(name: String) = GroupWireEvent.fromJson(fx.getValue(name).jsonObject)!!

    @Test fun metadataNameAboutPictureAndFlags() {
        val info = GroupInfo.from(event("metadata"), ref)!!
        assertEquals("Study Group", info.name)
        assertEquals("ask, share, learn", info.about)
        assertEquals("https://img.example.com/g.png", info.pictureUrl)
        assertFalse(info.isPrivate)
        assertFalse(info.isClosed)
        val other = GroupRef.make("wss://groups.example.com", "another").refOrNull()!!
        assertNull(GroupInfo.from(event("metadata"), other))
    }

    @Test fun adminsKeepEveryRoleAndSkipJunk() {
        val admins = GroupMember.list(event("admins"), ref)!!
        assertEquals(listOf(GroupMember("a".repeat(64), listOf("admin"))), admins)
        val members = GroupMember.list(event("members"), ref)!!
        assertEquals(3, members.size)
        assertTrue(members.any { it.pubkey == me })
        assertNull(GroupMember.list(event("metadata"), ref))
    }

    @Test fun messagesOfThisGroupOnlyInOrderOnce() {
        val timeline = GroupTimeline()
        for (name in listOf("chatMine", "chatOther", "chatOtherGroup", "chatMine", "join")) {
            GroupMessage.from(event(name), ref, me)?.let { timeline.insert(it) }
        }
        assertEquals(listOf("welcome", "GM jumped in here"), timeline.messages.map { it.content })
        assertEquals(listOf(false, true), timeline.messages.map { it.isFromMe })
    }

    @Test fun joinConfirmedBy9000Or39002NamingMe() {
        assertTrue(GroupFrames.confirmsMember(event("putUser"), ref, me.uppercase()))
        assertTrue(GroupFrames.confirmsMember(event("members"), ref, me))
        assertFalse(GroupFrames.confirmsMember(event("putUser"), ref, "d".repeat(64)))
        assertFalse(GroupFrames.confirmsMember(event("chatMine"), ref, me))
    }

    @Test fun list10009NewestAndEntries() {
        val newest = GroupList10009.newest(listOf(event("list10009Older"), event("list10009"), event("metadata")), me)!!
        assertEquals(1764590082L, newest.createdAt)
        val entries = GroupList10009.entries(newest)
        assertEquals(listOf("groups.example.com'studygroup1", "other.example.com'named"), entries.map { it.ref.canonicalId })
        assertEquals(listOf(null, "Other"), entries.map { it.name })
    }

    @Test fun list10009TieGoesToLowerId() {
        val a = GroupWireEvent.of("2".repeat(64), me, 5, 10009, emptyList(), "")
        val b = GroupWireEvent.of("1".repeat(64), me, 5, 10009, emptyList(), "")
        assertEquals(b.id, GroupList10009.newest(listOf(a, b), me)?.id)
        assertNull(GroupList10009.newest(listOf(a), "e".repeat(64)))
    }

    @Test fun fixtureFipsRefIsRefused() {
        assertEquals(GroupRef.Parsed.Refused(GroupRef.ParseError.MESH_RELAY), GroupRef.parse(fx.str("fipsRef")))
    }

    @Test fun fixtureRelayAnswers() {
        val ok = GroupFrames.answer(fx.getValue("okAccepted").jsonArray) as GroupFrames.Answer.Ok
        assertTrue(ok.accepted)
        val restricted = GroupFrames.answer(fx.getValue("okRestricted").jsonArray) as GroupFrames.Answer.Ok
        assertEquals("You are not a member of this group", GroupFrames.reason(restricted.message))
        val auth = GroupFrames.answer(fx.getValue("okAuthRequired").jsonArray) as GroupFrames.Answer.Ok
        assertTrue(GroupFrames.isAuthRequired(auth.message))
        val closed = GroupFrames.answer(fx.getValue("closedAuthRequired").jsonArray) as GroupFrames.Answer.Closed
        assertEquals("grp-content", closed.subscription)
        assertTrue(GroupFrames.isAuthRequired(closed.message))
    }

    @Test fun filtersUseHForContentAndDForMetadata() {
        val content = GroupFrames.contentFilter(ref)
        assertEquals(listOf("studygroup1"), content.getValue("#h").jsonArray.map { it.jsonPrimitive.content })
        assertNull(content["#d"])
        val (meta, live) = GroupFrames.metadataFilters(ref)
        for (f in listOf(meta, live)) {
            assertEquals(listOf("studygroup1"), f.getValue("#d").jsonArray.map { it.jsonPrimitive.content })
            assertNull(f["#h"])
        }
        // relay29 refuses a REQ whose filter mixes 39000-39002 with any other kind: 39004 rides alone.
        assertEquals(listOf(39000, 39001, 39002), meta.getValue("kinds").jsonArray.map { it.jsonPrimitive.content.toInt() })
        assertEquals(listOf(39004), live.getValue("kinds").jsonArray.map { it.jsonPrimitive.content.toInt() })
        val membership = GroupFrames.membershipFilter(ref, me.uppercase(), 7)
        assertEquals(listOf(me), membership.getValue("#p").jsonArray.map { it.jsonPrimitive.content })
    }

    @Test fun tags() {
        assertEquals(listOf(listOf("h", "studygroup1")), GroupFrames.chatTags(ref))
        assertEquals(listOf(listOf("h", "studygroup1")), GroupFrames.joinTags(ref, " "))
        assertEquals(listOf(listOf("h", "studygroup1"), listOf("code", "abc")), GroupFrames.joinTags(ref, "abc"))
        assertEquals(listOf(listOf("h", "studygroup1")), GroupFrames.leaveTags(ref))
    }

    @Test fun wireEventRejectsBadIds() {
        fun obj(id: String, tags: String) = Json.parseToJsonElement(
            """{"id":"$id","pubkey":"$me","created_at":1,"kind":9,"tags":$tags,"content":""}""",
        ).jsonObject
        assertNull(GroupWireEvent.fromJson(obj("x", "[]")))
        val ev = GroupWireEvent.fromJson(obj(me, """[["h","g"],[1,2]]"""))
        assertNotNull(ev)
        assertEquals(listOf(listOf("h", "g")), ev!!.tags)
        assertNull(GroupWireEvent.fromJson(JsonObject(obj(me, "[]") + ("kind" to JsonPrimitive("9")))))
    }

    @Test fun mergeDropsLeavesAddsJoinsOnce() {
        val a = GroupList10009.Entry(GroupRef.parse("a.com'one").refOrNull()!!, null)
        val b = GroupList10009.Entry(GroupRef.parse("b.com'two").refOrNull()!!, "Two")
        val c = GroupList10009.Entry(GroupRef.parse("c.com'three").refOrNull()!!, null)
        assertEquals(listOf(b, c), GroupList10009.merged(listOf(a, b), listOf(b, c), setOf(a.ref)))
        val tags = GroupList10009.tags(listOf(b, c))
        assertEquals(listOf(listOf("group", "two", "wss://b.com", "Two"), listOf("group", "three", "wss://c.com")), tags)
        assertEquals(listOf(b, c), GroupList10009.entries(tags))
    }


    @Test
    fun timelineKeepsOrderForAnyArrivalOrder() {
        // A history arrives newest first, live ones after, some twice: oldest first either way.
        val rnd = java.util.Random(3)
        val all = (1..300).map { n -> GroupMessage("%064x".format(n), "p", "m$n", (n / 3).toLong(), 9, false) }
        val timeline = GroupTimeline()
        (all.reversed() + all.shuffled(rnd).take(50)).forEach { timeline.insert(it) }
        val want = all.sortedWith(compareBy<GroupMessage> { it.createdAt }.thenBy { it.id })
        assertEquals(want.map { it.id }, timeline.messages.map { it.id })
    }
}
