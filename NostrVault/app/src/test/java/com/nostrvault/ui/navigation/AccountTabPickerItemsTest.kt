package com.nostrvault.ui.navigation

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * The profile picture's hold menu (Logen 2026-11-06, Relays page plan D-O11):
 * App settings, Dock settings, Vault Mesh, Relay settings and the Mesh browser on top, then a divider, then the accounts. The overlay
 * draws its items bottom-up, so the list starts with the bottom row.
 */
class AccountTabPickerItemsTest {
    private val a = "npub1aaaaaaaaaaaaaaaaaaaa"
    private val b = "npub1bbbbbbbbbbbbbbbbbbbb"

    /** What the overlay draws top to bottom. */
    private fun drawn(npubs: List<String>) = AccountTabPicker.items(npubs).reversed()

    @Test fun appMeshRelaySettingsOnTopThenAccounts() {
        assertEquals(listOf(AccountTabPicker.APP_SETTINGS, AccountTabPicker.DOCK_SETTINGS, AccountTabPicker.MESH_SETTINGS, AccountTabPicker.RELAY_SETTINGS, AccountTabPicker.MESH_BROWSER, b, a), drawn(listOf(a, b)))
    }

    @Test fun oneAccountStillHasAllSettingsRows() {
        assertEquals(listOf(AccountTabPicker.APP_SETTINGS, AccountTabPicker.DOCK_SETTINGS, AccountTabPicker.MESH_SETTINGS, AccountTabPicker.RELAY_SETTINGS, AccountTabPicker.MESH_BROWSER, a), drawn(listOf(a)))
    }

    @Test fun settingsIdsAreNamedAndNeverAnNpub() {
        assertEquals("App settings", AccountTabPicker.settingsLabel(AccountTabPicker.APP_SETTINGS))
        assertEquals("Dock settings", AccountTabPicker.settingsLabel(AccountTabPicker.DOCK_SETTINGS))
        assertEquals("Vault Mesh", AccountTabPicker.settingsLabel(AccountTabPicker.MESH_SETTINGS))
        assertEquals("Relay settings", AccountTabPicker.settingsLabel(AccountTabPicker.RELAY_SETTINGS))
        assertEquals("Mesh browser", AccountTabPicker.settingsLabel(AccountTabPicker.MESH_BROWSER))
        assertNull(AccountTabPicker.settingsLabel(a))
        listOf(AccountTabPicker.APP_SETTINGS, AccountTabPicker.DOCK_SETTINGS, AccountTabPicker.MESH_SETTINGS, AccountTabPicker.RELAY_SETTINGS, AccountTabPicker.MESH_BROWSER).forEach { assert(!it.startsWith("npub1")) }
    }
}
