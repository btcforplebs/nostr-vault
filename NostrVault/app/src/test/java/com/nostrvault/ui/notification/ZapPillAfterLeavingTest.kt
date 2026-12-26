package com.nostrvault.ui.notification

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/** Leaving the page a zap started on: the zap finishes and its pill ends, instead of "Zapping…" staying up. */
@OptIn(ExperimentalCoroutinesApi::class)
class ZapPillAfterLeavingTest {
    @Before fun setUp() = Dispatchers.setMain(UnconfinedTestDispatcher())
    @After fun tearDown() = Dispatchers.resetMain()

    private fun pillAfterLeaving(answer: Result<Unit>): ZapStatus {
        val pills = NotificationManager()
        val page = CoroutineScope(Job() + Dispatchers.Unconfined)
        val paid = CompletableDeferred<Result<Unit>>()
        page.launch { pills.zapping("Bob", 21) { paid.await() } }
        page.cancel()
        paid.complete(answer)
        return pills.notifications.value.filterIsInstance<ZapNotification>().single().status
    }

    @Test fun itSaysItWentThrough() = assertEquals(ZapStatus.SUCCESS, pillAfterLeaving(Result.success(Unit)))

    @Test fun itSaysItFailed() =
        assertTrue(pillAfterLeaving(Result.failure(RuntimeException("refused"))) is ZapStatus.FAILED)
}
