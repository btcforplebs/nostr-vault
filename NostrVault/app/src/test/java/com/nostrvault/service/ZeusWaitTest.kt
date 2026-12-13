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

/** Open Zeus: the pill after 5 s with no reply, and a return only counts while it shows. */
class ZeusWaitTest {
    @Test fun quickReplyNeverShows() = runTest {
        val wait = ZeusWait()
        assertEquals("paid", wait.around { delay(4_900); "paid" })
        assertFalse(wait.showing.value)
    }

    @Test fun showsAfterFiveSecondsUntilTheReply() = runTest {
        val wait = ZeusWait()
        val pay = launch { wait.around { delay(30_000) } }
        advanceTimeBy(4_999); runCurrent()
        assertFalse(wait.showing.value)
        advanceTimeBy(2); runCurrent()
        assertTrue(wait.showing.value)
        pay.join()
        assertFalse(wait.showing.value)
    }

    @Test fun aReturnCountsOnlyWhileThePillShows() = runTest {
        val wait = ZeusWait()
        var returns = 0
        val watch = launch { wait.returns.collect { returns++ } }
        runCurrent()
        wait.appReturned() // nothing waiting: no re-send
        runCurrent()
        assertEquals(0, returns)
        val pay = launch { wait.around { delay(20_000) } }
        advanceTimeBy(6_000); runCurrent()
        wait.appReturned()
        runCurrent()
        assertEquals(1, returns)
        pay.join()
        wait.appReturned() // answered: no re-send
        runCurrent()
        assertEquals(1, returns)
        watch.cancel()
    }

    @Test fun aFailedPaymentStillClearsThePill() = runTest {
        val wait = ZeusWait()
        runCatching { wait.around<Unit> { delay(8_000); error("refused") } }
        assertFalse(wait.showing.value)
    }
}
