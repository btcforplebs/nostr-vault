package com.nostrvault.util

import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.currentTime
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** RT-4: the Vault list under a 1/s burst of 12 import ticks, in virtual time. */
@OptIn(ExperimentalCoroutinesApi::class)
class ThrottleLatestTest {

    /** Times (ms after the first tick) the list read ran. */
    private fun burstRuns(pipeline: suspend Flow<Unit>.(suspend () -> Unit) -> Unit): List<Long> {
        val runs = mutableListOf<Long>()
        runTest {
            val ticks = MutableSharedFlow<Unit>(extraBufferCapacity = 64)
            val job = launch { ticks.pipeline { runs += currentTime } }
            runCurrent()
            repeat(12) { i ->
                ticks.emit(Unit)
                if (i < 11) delay(1_000)
            }
            delay(5_000)
            job.cancel()
            advanceUntilIdle()
        }
        return runs
    }

    @Test fun `a 1 per s burst of 12 reads the list within 1_5 s and keeps reading`() {
        val before = burstRuns { action -> collectLatest { delay(1_500); action() } }
        val after = burstRuns { action -> throttleLatest(1_500) { action() } }
        println("RT-4 first read after first tick: before=${before.firstOrNull()} ms after=${after.firstOrNull()} ms; reads before=${before.size} after=${after.size}")
        assertEquals(12_500L, before.first())
        assertEquals(1_500L, after.first())
        // Read through the burst, not only at its end, and the last tick is read too.
        assertTrue(after.size >= 7)
        assertTrue(after.last() >= 11_000)
    }

    @Test fun `one tick reads once after the wait`() {
        val runs = mutableListOf<Long>()
        runTest {
            val ticks = MutableSharedFlow<Unit>(extraBufferCapacity = 8)
            val job = launch { ticks.throttleLatest(1_500) { runs += currentTime } }
            runCurrent()
            ticks.emit(Unit)
            delay(10_000)
            job.cancel()
        }
        assertEquals(listOf(1_500L), runs)
    }
}
