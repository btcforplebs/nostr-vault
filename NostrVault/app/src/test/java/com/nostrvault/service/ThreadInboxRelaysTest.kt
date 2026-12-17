package com.nostrvault.service

import org.junit.Assert.assertEquals
import org.junit.Test

class ThreadInboxRelaysTest {
    @Test
    fun onlyPublicRelaysAreDialed() {
        val list = listOf(
            "ws://192.168.1.5:7777",
            "wss://printer.local",
            "wss://127.0.0.2",
            "wss://[::ffff:127.0.0.1]",
            "wss://10.0.0.9",
            "wss://relay.example.com",
        )
        assertEquals(listOf("wss://relay.example.com"), threadInboxRelays(list))
    }

    @Test
    fun cappedAndNoDuplicates() {
        val list = listOf(
            "wss://a.example.com", "wss://A.example.com", "wss://b.example.com",
            "wss://c.example.com", "wss://d.example.com",
        )
        assertEquals(3, threadInboxRelays(list).size)
        assertEquals("wss://a.example.com", threadInboxRelays(list).first())
    }
}
