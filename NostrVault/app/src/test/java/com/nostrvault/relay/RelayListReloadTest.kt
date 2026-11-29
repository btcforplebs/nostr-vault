package com.nostrvault.relay

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** A Settings > Relays Save reloads the running relay's lists instead of restarting it (perf review 2026-11-28 #5). */
class RelayListReloadTest {
    private val running = RelayConfiguration.LaunchInputs(
        env = mapOf("RELAY_PORT" to "3355"),
        importSeedRelays = listOf("wss://a.example"),
        blastrRelays = listOf("wss://a.example"),
        dmRelays = listOf("wss://dm.example"),
    )

    @Test fun `a change to the relay lists alone is reloaded`() {
        val saved = running.copy(
            importSeedRelays = listOf("wss://a.example", "wss://b.example"),
            blastrRelays = emptyList(),
            dmRelays = listOf("wss://dm2.example"),
        )
        assertTrue(RelayConfiguration.onlyListsDiffer(saved, running))
    }

    @Test fun `anything else the relay starts with still restarts it`() {
        val saved = running.copy(blastrRelays = listOf("wss://b.example"), env = mapOf("RELAY_PORT" to "4444"))
        assertFalse(RelayConfiguration.onlyListsDiffer(saved, running))
        assertFalse(RelayConfiguration.onlyListsDiffer(running.copy(whitelist = listOf("npub1x")), running))
    }

    @Test fun `no change is not a reload`() {
        assertFalse(RelayConfiguration.onlyListsDiffer(running, running))
    }
}
