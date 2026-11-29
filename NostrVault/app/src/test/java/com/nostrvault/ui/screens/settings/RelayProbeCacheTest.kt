package com.nostrvault.ui.screens.settings

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class RelayProbeCacheTest {
    @After fun tearDown() = RelayProbeCache.clear()

    @Test fun `a speed is kept five minutes, a failure one`() {
        RelayProbeCache.put("wss://a", RelayProbeResult.Answered(120), now = 0)
        RelayProbeCache.put("wss://b", RelayProbeResult.Unreachable("no answer"), now = 0)
        assertEquals(setOf("wss://a", "wss://b"), RelayProbeCache.fresh(now = 59_000).keys)
        assertEquals(setOf("wss://a"), RelayProbeCache.fresh(now = 60_000).keys)
        assertEquals(RelayProbeResult.Answered(120), RelayProbeCache.fresh(now = 299_000)["wss://a"])
        assertTrue(RelayProbeCache.fresh(now = 300_000).isEmpty())
    }

    @Test fun `a probe still running is not kept`() {
        RelayProbeCache.put("wss://a", RelayProbeResult.Probing, now = 0)
        assertTrue(RelayProbeCache.fresh(now = 1).isEmpty())
    }
}
