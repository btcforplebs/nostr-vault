package com.nostrvault.ui.screens.profile

import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.filter
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.currentTime
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Someone with no relay list: the wait ends when the list relays have all
 * answered, not after a fixed 6 s (it showed "no posts" at 12.1 s with the
 * empty retry's second 6 s).
 */
@OptIn(ExperimentalCoroutinesApi::class)
class ProfileListWaitTest {
    private val outbox = MutableStateFlow<List<String>>(emptyList())
    private val listed = outbox.filter { it.isNotEmpty() }.map { it.take(3) }

    @Test fun noListEndsWhenEveryListRelayAnswered() = runTest {
        val got = awaitProfileOutbox(listed, lookup = { delay(900) }, current = { outbox.value })
        assertEquals(emptyList<String>(), got)
        assertEquals(900 + LIST_SETTLE_MS, currentTime)
        assertTrue(currentTime < ProfileFirstLoad.LIST_WAIT_MS)
    }

    @Test fun listArrivingEndsTheWaitAtOnce() = runTest {
        launch { delay(400); outbox.value = listOf("wss://a", "wss://b", "wss://c", "wss://d") }
        val got = awaitProfileOutbox(listed, lookup = { awaitCancellation() }, current = { outbox.value })
        assertEquals(listOf("wss://a", "wss://b", "wss://c"), got)
        assertEquals(400L, currentTime)
    }

    @Test fun listLandingJustAfterTheLastEoseStillCounts() = runTest {
        launch { delay(1_000); outbox.value = listOf("wss://late") }
        val got = awaitProfileOutbox(listed, lookup = { delay(900) }, current = { outbox.value })
        assertEquals(listOf("wss://late"), got)
    }

    @Test fun silentRelaysStillCappedAtTheListWait() = runTest {
        val got = awaitProfileOutbox(listed, lookup = { awaitCancellation() }, current = { outbox.value })
        assertEquals(emptyList<String>(), got)
        assertEquals(ProfileFirstLoad.LIST_WAIT_MS, currentTime)
    }
}
