package com.nostrvault.util

import com.nostrvault.service.DMRumor
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Test

class NostrEventIdTest {
    @Test
    fun `matches a known NIP-01 id`() {
        // sha256(JSON.stringify(event)) in node, which is what nostr-tools getEventHash does.
        val id = NostrEventId.of(
            pubkey = "79be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798",
            createdAt = 1_700_000_000,
            kind = 14,
            tags = listOf(listOf("p", "c6047f9441ed7d6d3045406e95c07cd85c778e4b8cef3ca7abac09b95c709ee5")),
            content = "hi \"there\"\n✓",
        )
        assertEquals(EXPECTED, id)
    }

    @Test
    fun `a pinned-time rumor has one id, whoever its copy is sealed to`() {
        val rumor = DMRumor(at = 1_700_000_000)
        val a = rumor.id("a".repeat(64), "b".repeat(64), "hi")
        val o = Json.parseToJsonElement(rumor.build("a".repeat(64), "b".repeat(64), "hi")).jsonObject
        assertEquals(a, NostrEventId.of(o))
        assertEquals(a, rumor.id("a".repeat(64), "b".repeat(64), "hi"))
    }

    private companion object {
        const val EXPECTED = "a5a66bb904ddb46c832c778d468df7e962084097a1f5c23c324c8f117a07c4cf"
    }
}
