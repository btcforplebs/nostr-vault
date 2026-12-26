package com.nostrvault.ui.screens

import org.junit.Assert.assertEquals
import org.junit.Test

/** "@Name" in the composer always tags the person picked, namesakes included (AN1 bug 5). */
class ComposeMentionTokensTest {
    private val one = "a".repeat(64)
    private val two = "b".repeat(64)
    private val map = mapOf("@Alex" to one, "@Alex·bbbbbbbb" to two)
    private fun nostr(text: String, map: Map<String, String> = this.map) = ComposeMentionTokens.toNostr(text, map) { "npub1" + it.take(4) }

    @Test fun `two people with one name are each tagged`() {
        assertEquals(
            "thanks nostr:npub1aaaa and also nostr:npub1bbbb!",
            nostr("thanks @Alex and also @Alex·bbbbbbbb!"),
        )
    }

    @Test fun `a half deleted suffix tags nobody`() {
        assertEquals("hi @Alex·bbbb", nostr("hi @Alex·bbbb"))
    }

    @Test fun `a name that can't be encoded never becomes its namesake`() {
        assertEquals("hi @Alex·bbbbbbbb", ComposeMentionTokens.toNostr("hi @Alex·bbbbbbbb", map) { if (it == two) null else "npub1x" })
    }

    @Test fun `punctuation around a mention and longer words behave as before`() {
        assertEquals("(nostr:npub1aaaa), @Alexander @Alex_2", nostr("(@Alex), @Alexander @Alex_2"))
        assertEquals("nostr:npub1bbbb and nostr:npub1aaaa", nostr("@Al Bo and @Al", mapOf("@Al" to one, "@Al Bo" to two)))
    }
}
