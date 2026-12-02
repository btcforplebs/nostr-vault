package com.nostrvault.service

import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The feed's injection refreshes the Vault on the relay's OK, trailing-edge (Apple InjectionNotifyGate, #2932). */
class InjectionNotifyGateTest {
    @Test
    fun `first OK posts after the settle`() {
        assertEquals(1_000L + InjectionNotifyGate.SETTLE_MS, InjectionNotifyGate.fireAt(1_000L, Long.MIN_VALUE / 2, null))
    }

    /** The old leading-edge throttle dropped this OK; now it posts at the end of the gap. */
    @Test
    fun `OK inside the gap posts at its end`() {
        val last = 1_000_000L
        assertEquals(last + InjectionNotifyGate.MIN_GAP_MS, InjectionNotifyGate.fireAt(last + 5_000, last, null))
    }

    @Test
    fun `a pending post covers later OKs`() {
        assertNull(InjectionNotifyGate.fireAt(1_000L, Long.MIN_VALUE / 2, 2_000L))
    }

    @Test
    fun `only an accepted OK counts`() {
        assertTrue(InjectionNotifyGate.isAcceptedOK("""["OK","abc",true,""]"""))
        assertTrue(InjectionNotifyGate.isAcceptedOK("""["OK","abc",true,"duplicate: have it"]"""))
        assertFalse(InjectionNotifyGate.isAcceptedOK("""["OK","abc",false,"blocked: no"]"""))
        assertFalse(InjectionNotifyGate.isAcceptedOK("""["EVENT","sub",{}]"""))
        assertFalse(InjectionNotifyGate.isAcceptedOK("""["NOTICE","OK"]"""))
    }

    @Test
    fun `the answer is the OK for this event, accepted or refused`() {
        assertTrue(InjectionNotifyGate.answers("""["OK","abc",true,""]""", "abc"))
        assertTrue(InjectionNotifyGate.answers("""["OK","abc",false,"blocked"]""", "abc"))
        assertFalse(InjectionNotifyGate.answers("""["OK","other",true,""]""", "abc"))
        assertFalse(InjectionNotifyGate.answers("""["EVENT","abc",{}]""", "abc"))
    }

    /** Two notes 5 s apart: the second is posted at the gap's end, not dropped. */
    @OptIn(ExperimentalCoroutinesApi::class)
    @Test
    fun `a burst then a second note both reach the Vault`() {
        val scope = TestScope(StandardTestDispatcher())
        val start = InjectionNotifyGate.ticks.value
        // Far enough past any earlier post that the first OK only settles.
        val t0 = System.currentTimeMillis() + 10 * InjectionNotifyGate.MIN_GAP_MS
        InjectionNotifyGate.answered(scope, now = t0)
        InjectionNotifyGate.answered(scope, now = t0 + 100) // same burst: covered
        scope.advanceTimeBy(InjectionNotifyGate.SETTLE_MS + 1)
        scope.runCurrent()
        assertEquals(start + 1, InjectionNotifyGate.ticks.value)
        // lastPost is the wall clock at post time; a second OK right after waits the gap.
        InjectionNotifyGate.answered(scope, now = System.currentTimeMillis() + 5_000)
        scope.advanceTimeBy(1_000)
        scope.runCurrent()
        assertEquals(start + 1, InjectionNotifyGate.ticks.value)
        scope.advanceTimeBy(InjectionNotifyGate.MIN_GAP_MS)
        scope.runCurrent()
        assertEquals(start + 2, InjectionNotifyGate.ticks.value)
    }
}
