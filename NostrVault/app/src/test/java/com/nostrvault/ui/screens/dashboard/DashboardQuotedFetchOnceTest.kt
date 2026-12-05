package com.nostrvault.ui.screens.dashboard

import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * V-D16: the relay half asks for quoted notes and their authors once, for the
 * list on screen; a second pair of effects asked again for all three lists.
 * Source-level (the screen needs a device).
 */
class DashboardQuotedFetchOnceTest {
    private val src = java.io.File("src/main/java/com/nostrvault/ui/screens/dashboard/DashboardScreen.kt").readText()

    @Test fun `quoted notes are asked for in one place`() {
        assertEquals(1, Regex("""fetchMissingQuotedNotes\(""").findAll(src).count())
    }

    @Test fun `quoted authors are asked for in one place`() {
        assertEquals(1, Regex("""fetchMissingQuotedProfiles\(""").findAll(src).count())
    }
}
