package com.nostrvault.service

import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** "Waiting for your signer…" only after 3 s, gone when the last request answers (Apple signerWaitHintDelay). */
class SignerWaitTest {
    @Test fun quickAnswerNeverShows() = runTest {
        val wait = SignerWait()
        var seen = false
        val watch = launch { wait.showing.collect { if (it) seen = true } }
        assertEquals("ok", wait.around { delay(2_900); "ok" })
        runCurrent()
        assertFalse(seen)
        assertFalse(wait.showing.value)
        watch.cancel()
    }

    @Test fun slowAnswerShowsAfterThreeSecondsUntilTheLastOneAnswers() = runTest {
        val wait = SignerWait()
        val a = launch { wait.around { delay(5_000) } }
        val b = launch { wait.around { delay(8_000) } }
        advanceTimeBy(2_999); runCurrent()
        assertFalse(wait.showing.value)
        advanceTimeBy(2); runCurrent()
        assertTrue(wait.showing.value)
        advanceTimeBy(2_500); runCurrent() // a answered, b still waiting
        assertTrue(wait.showing.value)
        advanceTimeBy(3_000); runCurrent()
        assertFalse(wait.showing.value)
        a.join(); b.join()
    }

    @Test fun aFailedRequestStillClearsThePill() = runTest {
        val wait = SignerWait()
        runCatching { wait.around<Unit> { delay(4_000); error("rejected") } }
        assertFalse(wait.showing.value)
    }
}
