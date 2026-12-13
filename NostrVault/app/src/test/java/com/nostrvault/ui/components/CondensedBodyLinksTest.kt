package com.nostrvault.ui.components

import org.junit.Assert.assertEquals
import org.junit.Test

class CondensedBodyLinksTest {
    @Test
    fun findsEachMentionInOrder() {
        val text = "hi @alice and @bob, @alice again"
        val r = CondensedBodyLinks.ranges(text, listOf("@alice" to "a", "@bob" to "b", "@alice" to "a"))
        assertEquals(listOf(3..8, 14..17, 20..25), r.map { it.first })
        assertEquals(listOf("a", "b", "a"), r.map { it.second })
    }

    @Test
    fun skipsALabelTheTextNoLongerHolds() {
        val r = CondensedBodyLinks.ranges("hello @bob", listOf("@gone" to "g", "@bob" to "b"))
        assertEquals(listOf((6..9) to "b"), r)
    }

    @Test
    fun noMentionsNoRanges() {
        assertEquals(emptyList<Pair<IntRange, String>>(), CondensedBodyLinks.ranges("plain", emptyList()))
    }
}
