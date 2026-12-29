package com.nostrvault.service

import android.content.Context
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.relay.HavenBridge
import com.nostrvault.relay.HavenConfig
import com.nostrvault.relay.RelayConfiguration
import com.nostrvault.relay.RelayForegroundService
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.unmockkAll
import io.mockk.verify
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/**
 * An export, import or restore stops the vault. Leaving the page cancels it, and the restart was skipped with it: the
 * vault stayed off, and "busy", until the app was killed (Android hunt 2026-12-22, bug 4).
 */
class RelayRestartsAfterLeavingTest {
    @get:Rule val tmp = TemporaryFolder()

    private lateinit var service: RelayImportService

    @Before fun setUp() {
        mockkObject(RelayForegroundService.Companion, RelayConfiguration, HavenBridge)
        every { RelayForegroundService.start(any(), any(), any()) } returns Unit
        every { RelayForegroundService.stop(any()) } returns Unit
        every { RelayConfiguration.ensureDirectories(any()) } returns Unit
        every { RelayConfiguration.generateEnvDictionary(any(), any()) } returns emptyMap()
        val context = mockk<Context>(relaxed = true) { every { filesDir } returns tmp.root }
        val store = mockk<ConfigStore>(relaxed = true) {
            every { config } returns kotlinx.coroutines.flow.MutableStateFlow(HavenConfig(ownerNpub = "npub1owner"))
        }
        service = RelayImportService(context, store, mockk(relaxed = true), mockk(relaxed = true))
    }

    @After fun tearDown() = unmockkAll()

    @Test fun `leaving the page mid-export still starts the vault again`() = runBlocking {
        var ran = false
        val job = launch(Dispatchers.Default) { service.withRelayStopped { ran = true; 0 } }
        while (!service.isBusy) delay(10)
        delay(200)
        job.cancelAndJoin()

        assertFalse("cut before the export ran", ran)
        verify(exactly = 1) { RelayForegroundService.start(any(), any(), any()) }
        assertFalse("still busy", service.isBusy)
        assertFalse(service.busy.value)
    }

    @Test fun `a restart refused in the background waits for the next foreground`() = runBlocking {
        every { RelayForegroundService.start(any(), any(), any()) } throws IllegalStateException("not allowed from the background")
        val job = launch(Dispatchers.Default) { service.withRelayStopped { 0 } }
        while (!service.isBusy) delay(10)
        job.cancelAndJoin()

        assertFalse("still busy", service.isBusy)
        assertTrue(service.takeRelayRestartPending())
    }
}
