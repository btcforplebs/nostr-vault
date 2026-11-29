package com.nostrvault.service

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MentionRelaysTest {
    @Test
    fun onlyLocalAndInboxRelaysAreAskedForMentions() {
        val keys = MentionRelays.keys(
            local = listOf("ws://127.0.0.1:3355", "ws://127.0.0.1:3355/inbox"),
            inbox = listOf("wss://relay.primal.net/", "wss://Relay.BTCforPlebs.com"),
        )
        assertTrue(MentionRelays.asks("wss://relay.primal.net", keys))
        assertTrue(MentionRelays.asks("wss://relay.btcforplebs.com/", keys))
        assertTrue(MentionRelays.asks("ws://127.0.0.1:3355/inbox", keys))
        // A relay you only post to, or a follow's outbox, is not your inbox.
        assertFalse(MentionRelays.asks("wss://relay.snort.social", keys))
    }
}
