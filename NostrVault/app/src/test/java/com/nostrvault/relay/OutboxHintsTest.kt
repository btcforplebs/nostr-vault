package com.nostrvault.relay

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class OutboxHintsTest {
    private val alice = "a".repeat(64)
    private val bob = "b".repeat(64)
    private val outboxes = mapOf(
        alice to listOf("ws://127.0.0.1:3355", "wss://192.168.1.5", "wss://alice.example"),
        bob to listOf("wss://bob.example/"),
    )

    @Test
    fun firstPublicOutboxOrNothing() {
        assertEquals("wss://alice.example", OutboxHints.of(alice, outboxes))
        assertNull(OutboxHints.of("c".repeat(64), outboxes))
        assertNull(OutboxHints.of(null, outboxes))
    }

    @Test
    fun kindOneReplyFillsRootReplyAndPeople() {
        val tags = listOf(
            listOf("e", "r", "", "root", alice),
            listOf("e", "x", "", "reply", bob),
            listOf("p", bob),
            listOf("p", "c".repeat(64)),
            listOf("q", "y", "", alice),
            listOf("t", "nostr"),
        )
        assertEquals(
            listOf(
                listOf("e", "r", "wss://alice.example", "root", alice),
                listOf("e", "x", "wss://bob.example/", "reply", bob),
                listOf("p", bob, "wss://bob.example/"),
                listOf("p", "c".repeat(64)),
                listOf("q", "y", "wss://alice.example", alice),
                listOf("t", "nostr"),
            ),
            OutboxHints.filled(tags, 1, outboxes),
        )
    }

    @Test
    fun commentReadsAuthorFromSlotThreeAndKeepsGivenHints() {
        val tags = listOf(
            listOf("E", "r", "", alice),
            listOf("e", "x", "wss://seen.example", bob),
            listOf("e", "z", "", alice),
        )
        assertEquals(
            listOf(
                listOf("E", "r", "wss://alice.example", alice),
                listOf("e", "x", "wss://seen.example", bob),
                listOf("e", "z", "wss://alice.example", alice),
            ),
            OutboxHints.filled(tags, 1111, outboxes),
        )
    }
}
