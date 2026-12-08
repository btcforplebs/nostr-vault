package com.nostrvault.service

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** DM replies: the NIP-17 `e` on the kind 14/15 rumor, written and read as Apple's DMReply.swift (agreed with Tory). */
class DMReplyTest {
    private val a = "a".repeat(64)
    private val b = "b".repeat(64)

    @Test fun `a reply rumor carries e with the parent and an empty hint, after the p`() {
        val rumor = DMRumor(at = 1_700_000_000, replyTo = a.uppercase())
        val o = Json.parseToJsonElement(rumor.build("c".repeat(64), "d".repeat(64), "yes")).jsonObject
        val tags = o["tags"]!!.jsonArray.map { t -> t.jsonArray.map { it.jsonPrimitive.content } }
        assertEquals(listOf(listOf("p", "d".repeat(64)), listOf("e", a, "")), tags)
        assertEquals(a, DMReply.parentId(14, tags))
    }

    @Test fun `every room member's copy is the same reply rumor`() {
        val rumor = DMRumor(to = listOf("d".repeat(64), "e".repeat(64)), at = 1_700_000_000, replyTo = a)
        val ids = listOf("d".repeat(64), "e".repeat(64), "c".repeat(64)).map { rumor.id("c".repeat(64), it, "hi") }.toSet()
        assertEquals(1, ids.size)
        assertNotEquals(DMRumor(to = listOf("d".repeat(64), "e".repeat(64)), at = 1_700_000_000).id("c".repeat(64), "d".repeat(64), "hi"), ids.first())
    }

    @Test fun `an e marked reply wins over an unmarked one`() {
        assertEquals(b, DMReply.parentId(14, listOf(listOf("e", a), listOf("e", b, "", "reply"))))
    }

    @Test fun `otherwise the first unmarked e, skipping root and mention`() {
        assertEquals(b, DMReply.parentId(15, listOf(listOf("e", a, "", "root"), listOf("e", b, ""), listOf("e", "c".repeat(64)))))
        assertNull(DMReply.parentId(14, listOf(listOf("e", a, "", "mention"))))
    }

    @Test fun `only 64-hex ids, lowercased, and only on kinds 14 and 15`() {
        assertNull(DMReply.parentId(14, listOf(listOf("e", "not-an-id"))))
        assertEquals(a, DMReply.parentId(14, listOf(listOf("e", a.uppercase()))))
        assertNull(DMReply.parentId(7, listOf(listOf("e", a))))
        assertNull(DMReply.parentId(null, listOf(listOf("e", a))))
        assertNull(DMReply.parentId(14, emptyList()))
    }
}
