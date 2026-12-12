package com.nostrvault.ui.screens.devices

import com.nostrvault.fips.HomeVaultSender
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class YourDevicesRulesTest {




    @Test
    fun `desktop Sync now follows the existing check button and needs a desktop vault to reach`() {
        assertTrue(YourDevicesRules.desktopSyncEnabled("wss://mac", checkRunning = false, checkRequested = false, relayReady = true))
        assertFalse(YourDevicesRules.desktopSyncEnabled("", checkRunning = false, checkRequested = false, relayReady = true))
        assertFalse(YourDevicesRules.desktopSyncEnabled("wss://mac", checkRunning = true, checkRequested = false, relayReady = true))
        assertFalse(YourDevicesRules.desktopSyncEnabled("wss://mac", checkRunning = false, checkRequested = true, relayReady = true))
        assertFalse(YourDevicesRules.desktopSyncEnabled("wss://mac", checkRunning = false, checkRequested = false, relayReady = false))
    }

    @Test
    fun `mobile Sync now is live only while something waits, as Send now`() {
        assertFalse(YourDevicesRules.mobileSendEnabled(HomeVaultSender.State()))
        assertTrue(YourDevicesRules.mobileSendEnabled(HomeVaultSender.State(waiting = 2)))
        assertTrue(YourDevicesRules.mobileSendEnabled(HomeVaultSender.State(publicPending = 1)))
    }
}
