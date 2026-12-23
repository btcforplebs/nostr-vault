package com.nostrvault.service

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/**
 * Keep asking a missed remote sign (Meshign e5c1199a step 3): iOS
 * SignerRetryTests, on the test scheduler's clock.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class SignerRetryTest {
    private class NoAnswer : Exception("no answer")
    private class Refused : Exception("refused")
    private class Cancelled : Exception("cancelled")
    private class Window : Exception("window")

    private fun TestScope.retry() = SignerRetry(clock = { testScheduler.currentTime })

    private suspend fun <T> SignerRetry.go(scope: TestScope, tryMs: Long = 30_000, windowMs: Long = SignerRetryPlan.WINDOW_MS,
                                           attempt: suspend (Int, () -> Boolean) -> T): T =
        run(scope = scope.backgroundScope, tryDeadlineMs = tryMs, windowMs = windowMs,
            cancelledError = { Cancelled() }, windowError = { Window() },
            isRetryable = { it is NoAnswer }, attempt = attempt)

    @Test fun backoffIs5_10_20_40_60ThenRepeats() {
        assertEquals(listOf(0L, 5_000L, 10_000L, 20_000L, 40_000L, 60_000L, 60_000L),
            (0..6).map(SignerRetryPlan::delayAfterTry))
        assertTrue(SignerRetryPlan.mayTryAgain(298_000))
        assertFalse(SignerRetryPlan.mayTryAgain(299_500))
    }

    @Test fun deadlinesAre30sRelayAnd60sFips() {
        assertEquals(30_000L, SignerAnswerDeadline.userActionMs("bunker://abc?relay=wss://r"))
        assertEquals(SignerAnswerDeadline.USER_ACTION_MS, SignerAnswerDeadline.userActionMs(""))
    }

    @Test fun firstAnswerReturnsWithOneTry() = runTest {
        val r = retry()
        assertEquals("signed", r.go(this) { _, _ -> "signed" })
        assertEquals(1, r.tries)
        assertFalse(r.retrying.value)
    }

    @Test fun missedTriesAreAskedAgainUntilOneLands() = runTest {
        val r = retry()
        val start = testScheduler.currentTime
        val out = r.go(this) { n, _ -> if (n < 3) throw NoAnswer() else "signed $n" }
        assertEquals("signed 3", out)
        assertTrue(r.retrying.value)
        // Fails at once, then 5 s and 10 s backoffs.
        assertEquals(15_000L, testScheduler.currentTime - start)
    }

    @Test fun aSilentTryIsAskedAgainAfterItsDeadlineAndBackoff() = runTest {
        val r = retry()
        val sent = mutableListOf<Long>()
        val out = r.go(this, tryMs = 30_000) { n, _ ->
            sent += testScheduler.currentTime
            if (n == 1) { delay(1_000_000); "never" } else "second"
        }
        assertEquals("second", out)
        assertEquals(listOf(0L, 35_000L), sent)
    }

    @Test fun aLateAnswerFromAnEarlierTryWinsAndTheNextIsDropped() = runTest {
        val r = retry()
        var late = 0
        val first = CompletableDeferred<String>()
        val second = CompletableDeferred<String>()
        val result = async {
            r.run(scope = backgroundScope, tryDeadlineMs = 30_000, cancelledError = { Cancelled() }, windowError = { Window() },
                isRetryable = { it is NoAnswer }, onLateAnswer = { late++ }) { n, _ -> if (n == 1) first.await() else second.await() }
        }
        advanceTimeBy(36_000); runCurrent()
        assertEquals(2, r.tries)
        first.complete("one")
        runCurrent()
        assertEquals("one", result.await())
        second.complete("two")
        runCurrent()
        assertEquals(1, late)
    }

    @Test fun aRefusalStopsAtOnceEvenFromAnOlderTry() = runTest {
        val r = retry()
        val first = CompletableDeferred<String>()
        val result = async {
            runCatching { r.go(this@runTest) { n, _ -> if (n == 1) first.await() else { delay(1_000_000); "x" } } }
        }
        advanceTimeBy(36_000); runCurrent()
        first.completeExceptionally(Refused())
        runCurrent()
        assertTrue(result.await().exceptionOrNull() is Refused)
        assertEquals(2, r.tries)
    }

    @Test fun cancelDropsALateAnswerAndSendsNothingAfter() = runTest {
        val r = retry()
        var late = 0
        val answer = CompletableDeferred<String>()
        val result = async {
            runCatching {
                r.run(scope = backgroundScope, tryDeadlineMs = 30_000, cancelledError = { Cancelled() }, windowError = { Window() },
                    isRetryable = { it is NoAnswer }, onLateAnswer = { late++ }) { _, _ -> answer.await() }
            }
        }
        advanceTimeBy(10_000); runCurrent()
        r.cancel()
        runCurrent()
        assertTrue(result.await().exceptionOrNull() is Cancelled)
        answer.complete("late")
        advanceTimeBy(600_000); runCurrent()
        assertEquals(1, late)
        assertEquals(1, r.tries)
    }

    @Test fun theWindowEndsIt() = runTest {
        val r = retry()
        val out = runCatching { r.go(this, windowMs = 60_000) { _, _ -> throw NoAnswer() } }
        assertTrue(out.exceptionOrNull() is Window)
        assertTrue(testScheduler.currentTime <= 60_000)
    }

    @Test fun neverMoreThanTwoTriesWaitingOnTheSigner() = runTest {
        val r = retry()
        var inFlight = 0
        var most = 0
        val out = runCatching {
            r.go(this, tryMs = 1_000, windowMs = 120_000) { _, _ ->
                inFlight++; most = maxOf(most, inFlight)
                try { delay(1_000_000); "x" } finally { inFlight-- }
            }
        }
        assertTrue(out.exceptionOrNull() is Window)
        assertEquals(2, most)
        assertEquals(2, r.tries)
    }

    @Test fun aNudgeSkipsTheBackoff() = runTest {
        val r = retry()
        val sent = mutableListOf<Long>()
        val result = async { r.go(this@runTest) { n, _ -> sent += testScheduler.currentTime; if (n < 3) throw NoAnswer() else "ok" } }
        runCurrent()
        r.nudge()
        runCurrent()
        assertEquals("ok", result.await())
        // Try 2 went at once on the nudge; try 3 after its own 10 s backoff.
        assertEquals(listOf(0L, 0L, 10_000L), sent)
    }

    @Test fun stillWantedIsFalseForATryOvertakenByANewerOne() = runTest {
        val r = retry()
        val wanted = mutableListOf<() -> Boolean>()
        launch {
            runCatching { r.go(this@runTest, windowMs = 60_000) { _, still -> wanted += still; delay(1_000_000); "x" } }
        }
        advanceTimeBy(36_000); runCurrent()
        assertEquals(2, wanted.size)
        assertFalse(wanted[0]())
        assertTrue(wanted[1]())
        r.cancel()
        runCurrent()
        assertFalse(wanted[1]())
        if (r.tries > 2) fail("sent after cancel")
    }
}
