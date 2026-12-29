package com.nostrvault.ui.navigation

import com.nostrvault.ui.navigation.DockScreen.FEED
import com.nostrvault.ui.navigation.DockScreen.MESSAGES
import com.nostrvault.ui.navigation.DockScreen.PROFILE
import com.nostrvault.ui.navigation.DockScreen.RELAYS
import com.nostrvault.ui.navigation.DockScreen.VAULT
import com.nostrvault.ui.navigation.DockScreen.WOT
import com.nostrvault.ui.screens.settings.dockCaption
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/** The dock's screens and their order (Dock settings). */
class DockLayoutTest {
    private val standard = listOf(FEED, MESSAGES, PROFILE, WOT, VAULT)

    @Test fun `an untouched dock is the one the app ships with`() {
        assertEquals(standard, DockLayout.fromSaved(null).shown)
        assertEquals(listOf(RELAYS), DockLayout.STANDARD.hidden)
    }

    @Test fun `vault cannot be removed or lost`() {
        assertEquals(standard, DockLayout.STANDARD.removing(VAULT).shown)
        assertEquals(listOf(VAULT), DockLayout.of(emptyList()).shown)
        // Five others and no Vault: Vault takes the fifth place.
        assertEquals(listOf(RELAYS, WOT, PROFILE, MESSAGES, VAULT), DockLayout.of(listOf(RELAYS, WOT, PROFILE, MESSAGES, FEED)).shown)
        assertEquals(listOf(VAULT, FEED, MESSAGES, PROFILE, WOT), DockLayout.of(listOf(VAULT) + standard.dropLast(1) + RELAYS).shown)
    }

    @Test fun `five at most, and never one twice`() {
        assertSame(DockLayout.STANDARD, DockLayout.STANDARD.adding(RELAYS))
        val swapped = DockLayout.STANDARD.removing(MESSAGES).adding(RELAYS)
        assertEquals(listOf(FEED, PROFILE, WOT, VAULT, RELAYS), swapped.shown)
        assertEquals(listOf(MESSAGES), swapped.hidden)
        assertEquals(listOf(FEED, VAULT), DockLayout.of(listOf(FEED, FEED, VAULT, FEED)).shown)
    }

    @Test fun `moving stops at the ends`() {
        assertEquals(listOf(MESSAGES, FEED, PROFILE, WOT, VAULT), DockLayout.STANDARD.moving(FEED, 1).shown)
        assertSame(DockLayout.STANDARD, DockLayout.STANDARD.moving(FEED, -1))
        assertSame(DockLayout.STANDARD, DockLayout.STANDARD.moving(VAULT, 1))
        assertSame(DockLayout.STANDARD, DockLayout.STANDARD.moving(RELAYS, 1))
    }

    @Test fun `a newer app's screen in what was saved is left out`() {
        assertEquals(listOf(RELAYS, VAULT, FEED), DockLayout.fromSaved("relays,someday,vault,feed").shown)
        assertEquals(listOf(VAULT), DockLayout.fromSaved("").shown)
    }

    /** Saved on people's phones: a renamed id would drop the screen from their dock. */
    @Test fun `the saved names stay as they are`() {
        assertEquals(listOf("feed", "messages", "profile", "wot", "vault", "relays"), DockScreen.entries.map { it.id })
    }

    @Test fun `the choice survives a restart, and nothing is saved before an edit`() {
        var disk: String? = null
        fun launch() = DockLayoutStore(read = { disk }, write = { disk = it })
        val first = launch()
        first.set(first.layout)
        assertNull(disk)
        first.set(first.layout.removing(FEED).moving(VAULT, -1))
        assertEquals(listOf(MESSAGES, PROFILE, VAULT, WOT), launch().layout.shown)
        launch().reset()
        assertNull(disk)
        assertEquals(DockLayout.STANDARD, launch().layout)
    }

    /** A tab lights, and is found, by its route: the same whatever the order. */
    @Test fun `each screen has one route of its own that keeps the bar`() {
        assertEquals(DockScreen.entries.size, DockScreen.entries.map { it.route }.toSet().size)
        for (screen in DockScreen.entries) {
            assertTrue(screen.name, showsBottomBar(screen.route))
            assertEquals(screen.route, selectedTabRoute(listOf(FEED.route, screen.route)))
        }
        assertEquals(PROFILE_TAB_ROUTE, PROFILE.route)
        assertFalse(showsBottomBar(Screen.DockSettings.route))
    }

    /** Settings opens from Profile; without it, only the Vault's menu could undo that. */
    @Test fun `settings can always be reached`() {
        assertFalse(DockLayout.STANDARD.needsSettingsInVault)
        val without = DockLayout.STANDARD.removing(PROFILE)
        assertTrue(without.needsSettingsInVault)
        assertTrue("its menu is in the dock", VAULT in without.shown)
        assertFalse(dockCaption(DockLayout.STANDARD).contains("App settings"))
        assertTrue(dockCaption(without).endsWith("App settings is in the menu at the top of Vault."))
    }

    @Test fun `back is unchanged while the feed is in the dock`() {
        for (screen in DockScreen.entries) assertEquals(DockBack.USUAL, dockBack(DockLayout.of(listOf(RELAYS, FEED)), screen))
    }

    @Test fun `without the feed, the first screen takes its place for back and opening`() {
        val dock = DockLayout.of(listOf(MESSAGES, WOT, VAULT))
        assertEquals(MESSAGES, dock.start)
        assertEquals(DockBack.LEAVE_APP, dockBack(dock, MESSAGES))
        // The Feed opened from Dock settings or a link included.
        for (screen in listOf(WOT, VAULT, FEED, RELAYS)) assertEquals(DockBack.TO_START, dockBack(dock, screen))
    }
}
