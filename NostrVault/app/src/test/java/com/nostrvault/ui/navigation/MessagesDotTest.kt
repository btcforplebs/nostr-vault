package com.nostrvault.ui.navigation

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The Messages tab's dot: DM unread or any group unread (Logen 283d8461). */
class MessagesDotTest {
    @Test fun litByDmsOrGroups() {
        assertFalse(MessagesDot.lit(0, false))
        assertTrue(MessagesDot.lit(2, false))
        assertTrue("a group alone lights it", MessagesDot.lit(0, true))
    }
}
