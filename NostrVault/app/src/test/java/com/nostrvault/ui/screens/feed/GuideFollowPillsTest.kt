package com.nostrvault.ui.screens.feed

import org.junit.Assert.assertEquals
import org.junit.Test

class GuideFollowPillsTest {
    @Test
    fun eachAuthorOnceNeverYouAtMostThree() {
        assertEquals(listOf("a", "b", "c"), GuideFollowPills.authors(listOf("a", "me", "a", "b", "c", "d"), self = "me"))
    }

    @Test
    fun labelSaysWhatTheTapDoes() {
        assertEquals("+ Follow Jordan", GuideFollowPills.label("Jordan", following = false))
        assertEquals("✓ Following Jordan", GuideFollowPills.label("Jordan", following = true))
    }
}
