package com.nostrvault.service

import org.junit.Assert.assertEquals
import org.junit.Test

class DMSendRelaysTest {
    private val own = listOf("wss://own1.example", "wss://own2.example", "wss://own3.example", "wss://own4.example")

    @Test
    fun messageInboxFirstAtMostThree() {
        val dm = listOf("ws://127.0.0.1:3355", "wss://a.example/", "wss://A.example", "wss://b.example", "wss://c.example", "wss://d.example")
        assertEquals(listOf("wss://a.example", "wss://b.example", "wss://c.example"), DMSendRelays.pick(dm, listOf("wss://r.example"), own))
    }

    @Test
    fun thenTheirInboxThenYourWriteRelays() {
        assertEquals(listOf("wss://r.example"), DMSendRelays.pick(listOf("ws://localhost:3355"), listOf("wss://r.example"), own))
        assertEquals(own.take(3), DMSendRelays.pick(null, emptyList(), own))
        assertEquals(emptyList<String>(), DMSendRelays.pick(null, null, emptyList()))
    }
}
