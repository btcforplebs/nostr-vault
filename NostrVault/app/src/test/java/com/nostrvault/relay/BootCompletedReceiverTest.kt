package com.nostrvault.relay

import android.content.Context
import android.content.Intent
import com.nostrvault.data.local.ConfigStore
import dagger.hilt.android.EntryPointAccessors
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.mockkStatic
import io.mockk.unmockkAll
import io.mockk.verify
import kotlinx.coroutines.flow.MutableStateFlow
import org.junit.After
import org.junit.Before
import org.junit.Test

/** The vault's start after a reboot or an update, and Android refusing it (crash on the 3.5.4 (180) walk). */
class BootCompletedReceiverTest {
    private val context = mockk<Context>(relaxed = true) { every { applicationContext } returns this@mockk }
    private var config = HavenConfig(ownerNpub = "npub1owner", hasCompletedSetup = true, autoStartRelay = true)

    @Before fun setUp() {
        mockkObject(RelayForegroundService.Companion)
        mockkStatic(EntryPointAccessors::class)
        every { RelayForegroundService.start(any(), any(), any()) } returns Unit
        every { EntryPointAccessors.fromApplication(any(), BootCompletedReceiver.BootReceiverEntryPoint::class.java) } answers {
            val store = mockk<ConfigStore>(relaxed = true) { every { config } returns MutableStateFlow(this@BootCompletedReceiverTest.config) }
            mockk { every { configStore() } returns store }
        }
    }

    @After fun tearDown() = unmockkAll()

    private fun receive(name: String) =
        BootCompletedReceiver().onReceive(context, mockk<Intent> { every { action } returns name })

    private fun starts(times: Int) = verify(exactly = times) { RelayForegroundService.start(any(), any(), any()) }

    @Test fun `an update and a reboot start the vault`() {
        receive(Intent.ACTION_MY_PACKAGE_REPLACED)
        receive(Intent.ACTION_BOOT_COMPLETED)
        starts(2)
    }

    @Test fun `Android refusing the start does not end the app`() {
        // ForegroundServiceStartNotAllowedException is one of these.
        every { RelayForegroundService.start(any(), any(), any()) } throws IllegalStateException("startForegroundService() not allowed")
        receive(Intent.ACTION_MY_PACKAGE_REPLACED)
        starts(1)
    }

    @Test fun `auto-start off starts nothing`() {
        config = config.copy(autoStartRelay = false)
        receive(Intent.ACTION_MY_PACKAGE_REPLACED)
        starts(0)
    }
}
