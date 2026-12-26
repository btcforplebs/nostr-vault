package com.nostrvault.data.remote

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/** At most six public-relay dials at once, started apart, in order; local relays never wait. */
class RelayDialGateTest {
    @Before fun reset() = RelayDialGate.resetForTest()
    @After fun clear() = RelayDialGate.resetForTest()

    private fun waitFor(what: String, ok: () -> Boolean) {
        val until = System.currentTimeMillis() + 5_000
        while (!ok()) {
            check(System.currentTimeMillis() < until) { "timed out waiting for $what" }
            Thread.sleep(10)
        }
    }

    @Test
    fun `only six public dials run at once, the rest wait their turn in order`() {
        val started = Collections.synchronizedList(mutableListOf<Int>())
        val tickets = Collections.synchronizedList(mutableListOf<RelayDialGate.Ticket>())
        repeat(10) { i ->
            RelayDialGate.enter("wss://relay$i.example") { t -> started.add(i); tickets.add(t) }
        }
        waitFor("six starts") { started.size == RelayDialGate.MAX_IN_FLIGHT }
        Thread.sleep(3 * RelayDialGate.STAGGER_MS)
        assertEquals((0 until 6).toList(), started.toList())
        assertEquals(6 to 4, RelayDialGate.load())

        tickets[0].release()
        tickets[0].release() // a second release frees nothing more
        waitFor("seventh start") { started.size == 7 }
        Thread.sleep(3 * RelayDialGate.STAGGER_MS)
        assertEquals(7, started.size)
        assertEquals(6, started.last())
        assertEquals(6 to 3, RelayDialGate.load())

        tickets.drop(1).forEach { it.release() }
        waitFor("all ten") { started.size == 10 }
        tickets.toList().forEach { it.release() }
        waitFor("gate empty") { RelayDialGate.load() == (0 to 0) }
    }

    @Test
    fun `public dials start at least the stagger apart`() {
        val at = Collections.synchronizedList(mutableListOf<Long>())
        val done = CountDownLatch(4)
        repeat(4) { i ->
            RelayDialGate.enter("wss://relay$i.example") { t -> at.add(System.nanoTime()); t.release(); done.countDown() }
        }
        assertTrue(done.await(5, TimeUnit.SECONDS))
        val gapsMs = at.zipWithNext { a, b -> (b - a) / 1_000_000 }
        assertTrue("gaps $gapsMs", gapsMs.all { it >= RelayDialGate.STAGGER_MS - 20 })
    }

    @Test
    fun `this device's relay and LAN relays skip the gate`() {
        repeat(RelayDialGate.MAX_IN_FLIGHT) { i -> RelayDialGate.enter("wss://relay$i.example") { } }
        waitFor("gate full") { RelayDialGate.load().first == RelayDialGate.MAX_IN_FLIGHT }
        var local = 0
        RelayDialGate.enter("ws://127.0.0.1:3355") { local++ }
        RelayDialGate.enter("ws://192.168.4.99:4869") { local++ }
        assertEquals(2, local)
        assertEquals(RelayDialGate.MAX_IN_FLIGHT to 0, RelayDialGate.load())
    }
}
