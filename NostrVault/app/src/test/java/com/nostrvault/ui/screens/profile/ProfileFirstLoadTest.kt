package com.nostrvault.ui.screens.profile

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ProfileFirstLoadTest {
    private val vault = "ws://127.0.0.1:3355"

    /** The vault's instant empty EOSE (the old bug) does not end the load. */
    @Test fun vaultEoseAloneDoesNotEndTheLoad() {
        val load = ProfileFirstLoad()
        assertFalse(load.onEose(vault))
        assertFalse(load.onEose("wss://relay.primal.net"))
        assertFalse(load.isDone())
    }

    /** Their write relays known: over only once every one of them answered. */
    @Test fun waitsForEveryOutboxRelay() {
        val load = ProfileFirstLoad()
        load.outboxKnown(listOf("wss://their.one", "wss://their.two/"))
        assertFalse(load.onEose(vault))
        assertFalse(load.onEose("wss://their.one"))
        assertTrue(load.onEose("WSS://their.two"))
    }

    /** An outbox relay that answered before the list was settled still counts. */
    @Test fun earlyEoseCountsOnceTheListArrives() {
        val load = ProfileFirstLoad()
        load.onEose("wss://their.one")
        load.outboxKnown(listOf("wss://their.one"))
        assertTrue(load.isDone())
    }

    /** No relay list: waits for primus, primal and snort (never nos.lol). */
    @Test fun noListWaitsForTheFallbackRelays() {
        val load = ProfileFirstLoad()
        load.noOutbox()
        assertFalse(load.onEose("wss://primus.nostr1.com"))
        assertFalse(load.onEose("wss://relay.primal.net"))
        assertTrue(load.onEose("wss://relay.snort.social"))
    }

    private var now = 1_000L
    private fun clocked() = ProfileFirstLoad { now }

    /** One dead outbox relay: over 1.5 s after the first one answered, not at the 8 s cap. */
    @Test fun deadOutboxRelayEndsAfterTheGrace() {
        val load = clocked()
        load.outboxKnown(listOf("wss://primal", "wss://dead"))
        assertFalse(load.onEose("wss://primal"))
        assertEquals(ProfileFirstLoad.GRACE_MS, load.graceTimerMs())
        assertNull("armed once", load.graceTimerMs())
        now += ProfileFirstLoad.GRACE_MS - 1
        assertFalse(load.isDone())
        now += 1
        assertTrue(load.isDone())
    }

    /** The grace runs from the first awaited answer, even one that came before the list. */
    @Test fun graceCountsFromAnEarlyAnswer() {
        val load = clocked()
        load.onEose("wss://primal")
        now += 1_000
        load.outboxKnown(listOf("wss://primal", "wss://dead"))
        assertEquals(500L, load.graceTimerMs())
    }

    /** The vault's or another relay's EOSE does not start the grace. */
    @Test fun unawaitedEoseStartsNoGrace() {
        val load = clocked()
        load.outboxKnown(listOf("wss://their.one"))
        load.onEose(vault)
        now += 10_000
        assertFalse(load.isDone())
        assertNull(load.graceTimerMs())
    }

    /** A refused socket counts as answered. */
    @Test fun failedSocketCountsAsAnswered() {
        val load = clocked()
        load.outboxKnown(listOf("wss://their.one", "wss://dead"))
        assertFalse(load.onEose("wss://their.one"))
        assertTrue(load.onFailed("wss://dead"))
    }
}
