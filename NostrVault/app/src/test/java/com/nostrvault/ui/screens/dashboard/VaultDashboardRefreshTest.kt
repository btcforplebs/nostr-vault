package com.nostrvault.ui.screens.dashboard

import com.nostrvault.relay.RelayForegroundService.RelayStatus
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** V-D9 / V-D10: the dashboard counts once per show, the GM tile reads every note only when the store changed, and off-screen merges wait. */
class VaultDashboardRefreshTest {
    @Test fun `a relay already running when the screen opens does not refresh again`() {
        assertFalse(VaultDashboardRefresh.onStatus(previous = null, now = RelayStatus.RUNNING))
    }

    @Test fun `the relay coming up while open refreshes`() {
        assertTrue(VaultDashboardRefresh.onStatus(RelayStatus.BOOTING, RelayStatus.RUNNING))
        assertTrue(VaultDashboardRefresh.onStatus(RelayStatus.IMPORTING, RelayStatus.RUNNING))
        assertTrue(VaultDashboardRefresh.onStatus(RelayStatus.OFFLINE, RelayStatus.RUNNING))
    }

    @Test fun `other status changes do not refresh`() {
        assertFalse(VaultDashboardRefresh.onStatus(RelayStatus.RUNNING, RelayStatus.RUNNING))
        assertFalse(VaultDashboardRefresh.onStatus(RelayStatus.RUNNING, RelayStatus.OFFLINE))
        assertFalse(VaultDashboardRefresh.onStatus(null, RelayStatus.BOOTING))
    }

    private val key = VaultDashboardRefresh.GreetingKey("aa", 1_000)

    @Test fun `GM counts are reused while the store is unchanged`() {
        assertEquals("c", VaultDashboardRefresh.reuse(key to "c", key, storeUnchanged = true))
    }

    @Test fun `GM counts are read again when the store changed, the day turned, or the account is another`() {
        assertNull(VaultDashboardRefresh.reuse(key to "c", key, storeUnchanged = false))
        assertNull(VaultDashboardRefresh.reuse(key to "c", key.copy(todayStartSec = 87_400), storeUnchanged = true))
        assertNull(VaultDashboardRefresh.reuse(key to "c", key.copy(owner = "bb"), storeUnchanged = true))
        assertNull(VaultDashboardRefresh.reuse<String>(null, key, storeUnchanged = true))
    }

    @Test fun `work asked while off screen runs once when it shows`() {
        val gate = OffScreenGate()
        repeat(5) { assertFalse(gate.request()) }
        assertTrue(gate.shown())
        assertTrue("on screen it runs at once", gate.request())
        gate.hidden()
        assertFalse(gate.request())
        assertTrue(gate.shown())
        assertFalse("nothing asked meanwhile", run { gate.hidden(); gate.shown() })
    }
}
