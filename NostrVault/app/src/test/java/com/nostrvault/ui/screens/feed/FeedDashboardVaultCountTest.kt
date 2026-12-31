package com.nostrvault.ui.screens.feed

import com.nostrvault.relay.RelayForegroundService
import com.nostrvault.relay.RelayForegroundService.RelayStatus
import com.nostrvault.service.StatsService
import io.mockk.coEvery
import io.mockk.coVerify
import io.mockk.mockk
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Before
import org.junit.Test

/**
 * The Dashboard's "Your vault" total is counted by the Dashboard itself. After an update no setup
 * runs and the Vault tab may never open, so nothing else counts and the line said 0 events.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class FeedDashboardVaultCountTest {
    private val stats = mockk<StatsService>(relaxed = true)

    @Before fun setUp() {
        Dispatchers.setMain(UnconfinedTestDispatcher())
        coEvery { stats.fetchCountsByKind(any(), any(), any()) } returns StatsService.CountResult.COMPLETE
    }

    @After fun tearDown() {
        RelayForegroundService._relayStatus.value = RelayStatus.OFFLINE
        Dispatchers.resetMain()
    }

    private fun dashboard() = FeedDashboardViewModel(
        mockk(relaxed = true), mockk(relaxed = true), mockk(relaxed = true), mockk(relaxed = true),
        mockk(relaxed = true), mockk(relaxed = true), mockk(relaxed = true), mockk(relaxed = true), stats,
    )

    @Test fun countsWhenTheRelayIsAlreadyUp() {
        RelayForegroundService._relayStatus.value = RelayStatus.RUNNING
        dashboard()
        coVerify(exactly = 1) { stats.fetchCountsByKind(null, any(), false) }
    }

    @Test fun waitsForTheRelayThenCountsOnceItRuns() {
        RelayForegroundService._relayStatus.value = RelayStatus.OFFLINE
        dashboard()
        coVerify(exactly = 0) { stats.fetchCountsByKind(any(), any(), any()) }
        RelayForegroundService._relayStatus.value = RelayStatus.RUNNING
        coVerify(exactly = 1) { stats.fetchCountsByKind(any(), any(), any()) }
    }

    @Test fun aFailedCountDoesNotCrashAndTheNextStartCountsAgain() {
        coEvery { stats.fetchCountsByKind(any(), any(), any()) } throws IllegalStateException("socket")
        RelayForegroundService._relayStatus.value = RelayStatus.RUNNING
        dashboard()
        RelayForegroundService._relayStatus.value = RelayStatus.OFFLINE
        RelayForegroundService._relayStatus.value = RelayStatus.RUNNING
        coVerify(exactly = 2) { stats.fetchCountsByKind(any(), any(), any()) }
    }
}
