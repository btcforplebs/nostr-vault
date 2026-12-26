package com.nostrvault.data.remote

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** A dial its caller drops after [WebSocketClient.ABANDONED_DIAL_HOLD_MS] holds the host like a timeout. */
class AbandonedDialHoldTest {
    private val t0 = 1_800_000_000_000L

    @Test
    fun `a dial dropped after the hold time counts as a timeout`() {
        assertTrue(WebSocketClient.abandonedDialIsTimeout(t0, t0 + WebSocketClient.ABANDONED_DIAL_HOLD_MS))
        assertTrue(WebSocketClient.abandonedDialIsTimeout(t0, t0 + 30_000))
    }

    @Test
    fun `a quick drop or a client that never dialled does not`() {
        assertFalse(WebSocketClient.abandonedDialIsTimeout(t0, t0 + WebSocketClient.ABANDONED_DIAL_HOLD_MS - 1))
        assertFalse(WebSocketClient.abandonedDialIsTimeout(0L, t0))
    }
}
