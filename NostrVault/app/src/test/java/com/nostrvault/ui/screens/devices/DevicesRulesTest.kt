package com.nostrvault.ui.screens.devices

import com.nostrvault.fips.DeviceRole
import com.nostrvault.fips.MeshSyncState
import com.nostrvault.fips.MyDevice
import com.nostrvault.relay.DesktopVault
import com.nostrvault.relay.DesktopVaultKind
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The one Your devices page's list and words (RESEARCH NV_V35_DEVICES_DASHBOARD_FLOW §2, §4). Apple twin: DevicesPageLogicTests. */
class DevicesRulesTest {
    private val now = 1_000_000L

    private fun device(npub: String, role: DeviceRole, inReach: Boolean = false, lastSeen: Long = 0, name: String = "") =
        MyDevice(npub, role, name = name, inReach = inReach, lastSeen = lastSeen)

    @Test
    fun `a desktop Vault and its device are one row, computers first in Vault order`() {
        val devices = listOf(
            device("p1", DeviceRole.PHONE), device("b", DeviceRole.BROWSER), device("h", DeviceRole.HOME_VAULT),
            device("m1", DeviceRole.MAC, name = "Studio"), device("m2", DeviceRole.MAC),
        )
        val vaults = listOf(
            DesktopVault(id = "web", name = "Web box", kind = DesktopVaultKind.BOX, httpsURL = "https://box.example.com", order = 1),
            DesktopVault(id = "v1", name = "Office", meshNpub = "m1", order = 0),
        )
        val entries = DevicesRules.entries(devices, vaults)
        assertEquals(listOf("m1", "vault:web", "m2", "h", "p1", "b"), entries.map { it.key })
        // The device's own name wins over the Vault's; a web-only Vault goes by its own.
        assertEquals("Studio", entries[0].name)
        assertEquals("Web box", entries[1].name)
        assertEquals(DevicesRules.Kind.COMPUTER, entries[0].kind)
        assertEquals(DevicesRules.Kind.HOME_BOX, entries[1].kind)
        assertEquals(DevicesRules.Kind.SPARE_PHONE, entries[3].kind)
        // Every device shows once.
        assertEquals(entries.size, entries.map { it.key }.toSet().size)
    }

    @Test
    fun `one wording for connected`() {
        assertEquals(DevicesRules.Status("Connected", true), DevicesRules.status(device("a", DeviceRole.PHONE, inReach = true), linkOn = true, now = now))
        // The link off: never "Connected", whatever the last read said.
        assertFalse(DevicesRules.status(device("a", DeviceRole.PHONE, inReach = true, lastSeen = now - 7200), linkOn = false, now = now).on)
        assertEquals("Last seen 2 h ago", DevicesRules.status(device("a", DeviceRole.PHONE, lastSeen = now - 7200), true, now).text)
        assertEquals("Not connected", DevicesRules.status(device("a", DeviceRole.PHONE), true, now).text)
        assertEquals("Not connected", DevicesRules.status(null, true, now).text)
    }

    @Test
    fun `the row's second line is the kind and its one fact`() {
        assertEquals("Computer · copied 5 min ago", DevicesRules.detail(DevicesRules.Kind.COMPUTER, now - 300, null, now))
        assertEquals("Computer", DevicesRules.detail(DevicesRules.Kind.COMPUTER, null, null, now))
        assertEquals("Spare phone · 12 waiting", DevicesRules.detail(DevicesRules.Kind.SPARE_PHONE, null, 12, now))
        assertEquals("Phone or tablet", DevicesRules.detail(DevicesRules.Kind.PHONE, now - 300, 3, now))
    }

    @Test
    fun `copy says copy, never sync`() {
        val sync = MeshSyncState(lastAt = mapOf("a" to now - 300, "f" to now - 60), running = "r", queued = listOf("q"), failed = mapOf("f" to "unreachable"))
        assertEquals("Up to date · copied 5 min ago", DevicesRules.copyLine("a", sync, null, now))
        assertEquals("Copying… · not copied yet", DevicesRules.copyLine("r", sync, null, now))
        assertEquals("Waiting to copy · not copied yet", DevicesRules.copyLine("q", sync, null, now))
        assertTrue(DevicesRules.copyState("f", sync, null)!!.failed)
        assertNull(DevicesRules.copyLine("never", sync, null, now))
    }

    @Test
    fun `send line and remove footers`() {
        assertEquals("3 waiting to send", DevicesRules.sendLine(3, 1, null))
        assertEquals("Everything sent", DevicesRules.sendLine(0, 0, now))
        assertEquals("Nothing to send yet", DevicesRules.sendLine(0, 0, null))
        for (k in DevicesRules.Kind.entries) assertTrue(DevicesRules.removeFooter(k).endsWith("stays there."))
    }

    @Test
    fun `Logen's three questions use Tidy's defaults in one place`() {
        assertEquals("Vault Link", DevicesDefaults.HELPER_APP_NAME)
        assertTrue(DevicesDefaults.LINK_SWITCH_IN_MORE_OPTIONS)
        assertFalse(DevicesDefaults.SHOW_HELPER_CARD)
    }
}
