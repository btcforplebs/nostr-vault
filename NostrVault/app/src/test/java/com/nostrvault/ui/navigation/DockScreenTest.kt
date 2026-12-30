package com.nostrvault.ui.navigation

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The dock's five buttons, and the WoT one's two sides. */
class DockScreenTest {
    @Test fun `the same five for everyone`() {
        assertEquals(listOf("Feed", "Messages", "Profile", "WoT", "Vault"), DockScreen.entries.map { it.label })
    }

    @Test fun `each has one route of its own that keeps the bar`() {
        assertEquals(DockScreen.entries.size, DockScreen.entries.map { it.route }.toSet().size)
        for (screen in DockScreen.entries) {
            assertTrue(screen.name, showsBottomBar(screen.route))
            assertEquals(screen.route, selectedTabRoute(listOf(DockScreen.FEED.route, screen.route)))
        }
        assertEquals(PROFILE_TAB_ROUTE, DockScreen.PROFILE.route)
    }

    @Test fun `the WoT button's sides`() {
        assertEquals(DockScreen.WOT.label, WebSide.TRUST.label)
        assertEquals("WoR", WebSide.RELAYS.label)
        assertEquals(listOf("Web of trust", "Web of relays"), WebSide.entries.map { it.spoken })
        for (side in WebSide.entries) assertEquals(side, side.other.other)
        // Saved on people's phones.
        assertEquals(listOf("trust", "relays"), WebSide.entries.map { it.id })
    }

    @Test fun `the side you left is there after a restart`() {
        var disk: String? = null
        fun launch() = WebSideStore(read = { disk }, write = { disk = it })
        assertEquals(WebSide.TRUST, launch().side)
        launch().show(WebSide.TRUST)
        assertNull(disk)
        launch().show(WebSide.RELAYS)
        assertEquals(WebSide.RELAYS, launch().side)
        launch().show(WebSide.TRUST)
        assertEquals(WebSide.TRUST, launch().side)
        disk = "someday"
        assertEquals(WebSide.TRUST, launch().side)
    }

    /** The river has no levels, so the dock names none on it. */
    @Test fun `only the globe says its level`() {
        assertEquals("Everyone", TabHold.Wot(WebSide.TRUST) {}.shownName)
        assertNull(TabHold.Wot(WebSide.RELAYS) {}.shownName)
    }
}
