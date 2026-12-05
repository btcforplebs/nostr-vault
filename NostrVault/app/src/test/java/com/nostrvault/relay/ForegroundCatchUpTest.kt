package com.nostrvault.relay

import org.junit.Assert.assertEquals
import org.junit.Test

/** RT-5: every return to the foreground asks for a catch-up, not the launch, not going away. */
class ForegroundCatchUpTest {
    @Test fun `a return to the foreground asks for a catch-up, each time`() {
        var asked = 0
        val c = ForegroundCatchUp { asked++ }
        // AppForegroundReporter: background on create, then the launch's start.
        c.onForeground(false)
        c.onForeground(true)
        assertEquals("the launch's own start does not ask", 0, asked)
        c.onForeground(false)
        assertEquals(0, asked)
        c.onForeground(true)
        assertEquals(1, asked)
        c.onForeground(false)
        c.onForeground(true)
        assertEquals(2, asked)
    }
}
