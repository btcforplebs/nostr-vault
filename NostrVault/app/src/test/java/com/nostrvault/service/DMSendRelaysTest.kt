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

    private val home = listOf(
        "wss://192.168.1.20", "wss://10.0.0.5:4848", "wss://172.16.3.4", "wss://100.64.0.9", "wss://169.254.1.1",
        "wss://umbrel.local", "wss://nas.lan", "wss://box.home.arpa", "wss://intranet", "ws://relay.example",
        "wss://127.0.0.2", "wss://localhost.", "wss://[::1]", "wss://[fd00::1]", "wss://[fe80::1]",
        "wss://[2002:c0a8:101::1]", "wss://[2001:0:1::1]", "wss://abc.onion", "wss://npub1abc.fips", "wss://site.fips.", "", "not a url",
    )

    @Test
    fun theirListsCountOnlyPublicRelays() {
        for (url in home) assertEquals(url, emptyList<String>(), DMSendRelays.theirs(listOf(url)))
        val public = listOf("wss://a.example/", "wss://b.example:444/inbox", "wss://8.8.8.8")
        assertEquals(listOf("wss://a.example", "wss://b.example:444/inbox", "wss://8.8.8.8"), DMSendRelays.theirs(home + public))
        assertEquals(listOf("wss://my_relay.example"), DMSendRelays.theirs(listOf(" wss://my_relay.example ")))
        assertEquals(listOf("wss://[2606:4700::1111]"), DMSendRelays.theirs(listOf("wss://[2606:4700::1111]")))
    }

    @Test
    fun theirHomeRelaysFallThroughToTheNextList() {
        assertEquals(listOf("wss://r.example"), DMSendRelays.pick(home, home + "wss://r.example", own))
        // Your own write relays are used as they are, home relays included.
        assertEquals(listOf("wss://192.168.1.20"), DMSendRelays.pick(home, home, listOf("wss://192.168.1.20")))
    }

    @Test
    fun yourOwnListKeepsYourHomeRelays() {
        val mine = listOf("ws://127.0.0.1:3355", "wss://192.168.1.20", "wss://umbrel.local", "wss://a.example")
        val kept = listOf("wss://192.168.1.20", "wss://umbrel.local", "wss://a.example")
        assertEquals(kept, DMSendRelays.listed(mine, own = true))
        assertEquals(kept, DMSendRelays.pick(mine, null, own, own = true))
        assertEquals(kept, DMSendRelays.pick(null, mine, own, own = true))
    }
}
