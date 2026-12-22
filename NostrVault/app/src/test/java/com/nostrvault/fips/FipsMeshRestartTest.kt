package com.nostrvault.fips

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.local.CredentialStore
import com.nostrvault.relay.HavenBridge
import com.nostrvault.relay.HavenConfig
import com.nostrvault.relay.MeshVaultDial
import com.nostrvault.relay.RelayConfiguration
import com.nostrvault.relay.RelayForegroundService
import com.nostrvault.relay.desktopVaultMeshNpubs
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.unmockkAll
import io.mockk.verify
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.runTest
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * Every engine restart drops every mesh link, seeds included. The Moto (2026-11-06) restarted twice for one device
 * link (setPeers and the My Devices watch both restarted) and once per tap on the middle server it already had.
 * Now a restart happens only when the engine would start differently: one link = 1 restart, a no-op tap = 0.
 */
class FipsMeshRestartTest {
    private val owner = "npub1owner"
    private val phone = "npub1qyqszqgpqyqszqgpqyqszqgpqyqszqgpqyqszqgpqyqszqgpqyqs8j9gdm"
    private val mac = "npub1qgpqyqszqgpqyqszqgpqyqszqgpqyqszqgpqyqszqgpqyqszqgpq2yz0cn"

    private val config = MutableStateFlow(
        HavenConfig(
            ownerNpub = owner, fipsMeshEnabled = true,
            fipsMesh = FipsMeshSettings(middleServer = FipsMeshSettings.MIDDLE_PUBLIC),
        ),
    )
    private val configStore = mockk<ConfigStore>(relaxed = true) {
        every { config } returns this@FipsMeshRestartTest.config
        // A real write, so the My Devices watch sees the change as it would on a phone.
        coEvery { updateAsync(any()) } coAnswers {
            val transform = firstArg<(HavenConfig) -> HavenConfig>()
            this@FipsMeshRestartTest.config.value = transform(this@FipsMeshRestartTest.config.value)
        }
    }

    @Before fun setUp() {
        mockkObject(CredentialStore, FipsBridge, HavenBridge)
        every { FipsBridge.isAvailable } returns true
        every { CredentialStore.readMeshNsec() } returns "nsec1saved"
        every { FipsBridge.start(any(), any()) } returns 0
        every { FipsBridge.stop() } returns Unit
        every { FipsBridge.export(any()) } returns 0
        every { FipsBridge.status() } returns FipsStatus(running = true)
        every { HavenBridge.setMeshServing(any()) } returns Unit
    }

    @After fun tearDown() {
        unmockkAll()
        RelayForegroundService.launchedInputs = null
        RelayConfiguration.macMeshRelay = null
        RelayConfiguration.pendingMeshRelay = null
        MeshVaultDial.failed = null
        MeshVaultDial.droppedAt = null
        MeshVaultDial.deadURL = null
    }

    private suspend fun running(): FipsMeshManager =
        FipsMeshManager(CredentialStore, configStore, CoroutineScope(UnconfinedTestDispatcher()), mockk(relaxed = true), mockk(relaxed = true))
            .also { assertTrue(it.start(persist = false)) }

    /** Restarts that have happened once the watch (on IO) has had time to act too. */
    private fun assertRestarts(n: Int) {
        if (n > 0) verify(timeout = 5_000, atLeast = n) { FipsBridge.stop() }
        Thread.sleep(300)
        verify(exactly = n) { FipsBridge.stop() }
    }

    @Test fun `linking a device restarts the engine once`() = runTest {
        val m = running()
        // PairDeviceViewModel.storeNow: the label first, then the peers.
        configStore.updateAsync { it.copy(fipsMesh = it.fipsMesh.copy(devices = listOf(FipsDevice(mac, DeviceRole.MAC, linkedBy = owner)))) }
        m.setPeers(listOf(mac))
        assertRestarts(1)
    }

    @Test fun `setting the peers it already has restarts nothing`() = runTest {
        config.value = config.value.copy(fipsPeers = listOf(mac))
        val m = running()
        m.setPeers(listOf(mac))
        m.setPeers(listOf(" $mac ", mac))
        assertRestarts(0)
    }

    @Test fun `tapping the middle server already chosen restarts nothing`() = runTest {
        val m = running()
        m.setAdvanced(FipsMeshSettings.DEFAULT_FINDER_RELAYS, FipsMeshSettings.MIDDLE_PUBLIC)
        m.setAdvanced(emptyList(), FipsMeshSettings.MIDDLE_PUBLIC)
        assertRestarts(0)
    }

    @Test fun `a new middle server or new finder relays still restart`() = runTest {
        val m = running()
        m.setAdvanced(emptyList(), FipsMeshSettings.MIDDLE_NONE)
        assertRestarts(1)
        m.setAdvanced(listOf("wss://relay.example"), FipsMeshSettings.MIDDLE_NONE)
        assertRestarts(2)
        m.setAdvanced(listOf("wss://relay.example"), FipsMeshSettings.MIDDLE_PUBLIC)
        assertRestarts(3)
    }

    @Test fun `removing a device still restarts`() = runTest {
        config.value = config.value.copy(fipsPeers = listOf(mac, phone))
        val m = running()
        m.setPeers(listOf(mac))
        assertRestarts(1)
    }

    // ── #2901: the local port the relay reaches the desktop Vault on dies with the engine ──

    private val deadURL = "ws://127.0.0.1:41234/abcdef0123456789"

    /** A running engine, and a relay launched with the desktop Vault's local address. */
    private suspend fun runningWithVault(): FipsMeshManager {
        config.value = config.value.copy(fipsMesh = config.value.fipsMesh.copy(devices = listOf(FipsDevice(mac, DeviceRole.MAC, linkedBy = owner))))
        assertEquals(listOf(mac), config.value.desktopVaultMeshNpubs)
        every { FipsBridge.ingress(any()) } returns FipsIngress(url = "http://127.0.0.1:42345/fedcba9876543210")
        return running().also {
            RelayConfiguration.macMeshRelay = RelayConfiguration.MacMeshRelay(mac, deadURL)
            RelayForegroundService.launchedInputs = RelayConfiguration.LaunchInputs(
                env = mapOf("MAC_RELAY_URL" to deadURL), importSeedRelays = emptyList(), blastrRelays = emptyList(), dmRelays = emptyList(),
            )
        }
    }

    @Test fun `an engine restart dials the desktop Vault again`() = runTest {
        val m = runningWithVault()
        verify(exactly = 0) { FipsBridge.ingress(any()) }
        m.setAdvanced(emptyList(), FipsMeshSettings.MIDDLE_NONE)
        verify(timeout = 5_000) { FipsBridge.ingress(mac) }
        // The new address is handed to a relay restart; with no service in this test it is then let go.
        val end = System.currentTimeMillis() + 5_000
        while ((RelayConfiguration.macMeshRelay != null || RelayConfiguration.pendingMeshRelay != null) && System.currentTimeMillis() < end) Thread.sleep(10)
        assertNull(RelayConfiguration.macMeshRelay)
        assertNull(RelayConfiguration.pendingMeshRelay)
    }

    @Test fun `an engine that doesn't come back leaves no dead address`() = runTest {
        val m = runningWithVault()
        every { FipsBridge.start(any(), any()) } returns 1
        m.setAdvanced(emptyList(), FipsMeshSettings.MIDDLE_NONE)
        assertNull(RelayConfiguration.macMeshRelay)
        assertTrue("still owed a dial", MeshVaultDial.droppedAt != null)
    }

    @Test fun `turning sharing off with a start that fails leaves no dead address`() = runTest {
        val m = runningWithVault()
        every { FipsBridge.start(any(), any()) } returns 1
        m.setShareRelay(false)
        assertNull(RelayConfiguration.macMeshRelay)
        assertTrue("still owed a dial", MeshVaultDial.droppedAt != null)
    }

    @Test fun `turning the mesh off leaves no dead address and no dial owed`() = runTest {
        val m = runningWithVault()
        m.stop()
        assertNull(RelayConfiguration.macMeshRelay)
        assertNull(MeshVaultDial.droppedAt)
    }

    @Test fun `the rule restarts for each start-time setting and not for the allowance`() {
        val base = HavenConfig(ownerNpub = owner, fipsPeers = listOf(mac))
        val started = MeshEnginePlan.options(base, null, maxServeBytes = 1234)
        assertFalse(MeshEnginePlan.restartNeeded(started, false, base, null))
        assertTrue(MeshEnginePlan.restartNeeded(null, false, base, null))
        assertTrue(MeshEnginePlan.restartNeeded(started, false, base.copy(fipsPeers = listOf(mac, phone)), null))
        assertTrue(MeshEnginePlan.restartNeeded(started, false, base.copy(homeVaultNpub = phone), null))
        assertTrue(MeshEnginePlan.restartNeeded(started, false, base.copy(fipsMesh = FipsMeshSettings(middleServer = FipsMeshSettings.MIDDLE_NONE)), null))
        assertTrue(MeshEnginePlan.restartNeeded(started, false, base.copy(fipsMesh = FipsMeshSettings(finderRelays = listOf("wss://relay.example"))), null))
        assertTrue(MeshEnginePlan.restartNeeded(started, true, base, null))
    }
}
