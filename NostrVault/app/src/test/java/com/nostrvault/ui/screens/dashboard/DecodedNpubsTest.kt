package com.nostrvault.ui.screens.dashboard

import org.junit.Assert.assertEquals
import org.junit.Test

/** V-D16: the whitelist is decoded once per list, not once per row. */
class DecodedNpubsTest {
    @Test fun `a hundred rows decode the whitelist once`() {
        var decodes = 0
        val d = DecodedNpubs { decodes++; it.removePrefix("npub") }
        val list = listOf("npubaa", "npubbb", "bad")
        repeat(100) { d.of(list) }
        assertEquals(3, decodes)
        assertEquals(setOf("aa", "bb", "bad"), d.of(list))
    }

    @Test fun `a changed whitelist is decoded again`() {
        var decodes = 0
        val d = DecodedNpubs { decodes++; if (it.startsWith("npub")) it.removePrefix("npub") else null }
        assertEquals(setOf("aa"), d.of(listOf("npubaa", "bad")))
        assertEquals(setOf("aa", "cc"), d.of(listOf("npubaa", "npubcc")))
        assertEquals(4, decodes)
        assertEquals(emptySet<String>(), d.of(null))
    }
}
