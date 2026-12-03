package com.nostrvault.service

import com.nostrvault.data.model.DMRoom
import com.nostrvault.data.model.groups.GroupMessage
import com.nostrvault.data.model.groups.GroupRef
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class DMReactionRumorTest {
    private val me = "a".repeat(64)
    private val bob = "b".repeat(64)
    private val carol = "c".repeat(64)
    private val target = "d".repeat(64)

    private fun tagsOf(json: String) =
        Json.parseToJsonElement(json).jsonObject["tags"]!!.jsonArray.map { t -> t.jsonArray.map { it.jsonPrimitive.content } }

    @Test
    fun `a 1-1 reaction names only the other person, then e and k`() {
        val rumor = DMReactionRumor.of(bob, me, 7, listOf(listOf("e", target), listOf("k", "14")), 1_700_000_000)!!
        val built = rumor.build(me, rumor.firstRecipient(bob, me), "🔥")
        assertEquals(7, Json.parseToJsonElement(built).jsonObject["kind"]!!.jsonPrimitive.int)
        assertEquals(listOf(listOf("p", bob), listOf("e", target), listOf("k", "14")), tagsOf(built))
    }

    @Test
    fun `a room reaction carries the room's whole p set, so it files under the same chat`() {
        val room = DMRoom.id(bob, listOf(carol, me), me)
        val rumor = DMReactionRumor.of(room, me, 5, listOf(listOf("e", target), listOf("k", "7")), 1)!!
        for (sealedTo in listOf(bob, carol, me)) {
            val ps = tagsOf(rumor.build(me, sealedTo, "")).filter { it[0] == "p" }.map { it[1] }.toSet()
            assertEquals(setOf(bob, carol), ps)
            assertEquals(room, DMRoom.id(me, ps.toList(), me))
        }
    }

    @Test
    fun `a room id that isn't one can't be reacted in`() {
        assertNull(DMReactionRumor.of("room:xyz", me, 7, emptyList(), 1))
    }

    @Test
    fun `a group reaction names the group, message, author and kind`() {
        val ref = GroupRef.make("wss://groups.example", "abc").refOrNull()!!
        val m = GroupMessage(target, bob, "hi", 1, 9, false)
        val tags = com.nostrvault.service.groups.GroupReacting.reactionTagsFor(ref, m, listOf("emoji", "x", "https://e.example/x.png"))
        assertEquals(listOf(listOf("h", "abc"), listOf("e", target), listOf("p", bob), listOf("k", "9"), listOf("emoji", "x", "https://e.example/x.png")), tags)
    }
}
