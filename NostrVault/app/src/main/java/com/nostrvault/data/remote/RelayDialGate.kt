package com.nostrvault.data.remote

import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/**
 * How many relay sockets the app dials at once, and how fast it starts them.
 *
 * Every feature owns its own [WebSocketClient]s, and on launch they all
 * dialled together. On the Moto (12-11) that was 288 dials and 1.2 MB of REQs
 * in the first 10 s. The phone's Wi-Fi uplink queued it all: the gateway ping
 * went from about 150 ms with the app closed to 5 s with it open. The dials
 * then hit their timeouts, were cancelled, and dialled again, sending every
 * REQ a second time. Now at most [MAX_IN_FLIGHT] public-relay dials are in
 * flight (from start until the socket opens or fails), and they start at
 * least [STAGGER_MS] apart. A dial waits its turn in order. This device's
 * relay and LAN relays don't count against the cap: they never use the
 * phone's uplink.
 */
object RelayDialGate {
    internal const val MAX_IN_FLIGHT = 6
    internal const val STAGGER_MS = 150L

    /** A slot whose socket never reports back is freed after this long (OkHttp's 10 s connect plus the TLS and upgrade). */
    internal const val SLOT_TIMEOUT_MS = 20_000L

    /** One granted dial. [release] frees its slot once; later calls do nothing. */
    class Ticket internal constructor(private val gate: RelayDialGate?, private val generation: Int = 0) {
        private val released = AtomicBoolean(false)
        fun release() {
            if (released.compareAndSet(false, true)) gate?.leave(generation)
        }
    }

    /** A ticket for a dial that never counted (local and LAN hosts). */
    internal val FREE = Ticket(null)

    private val waiting = ArrayDeque<(Ticket) -> Unit>()
    private var inFlight = 0
    private var nextStartMs = 0L

    /** Bumped by [resetForTest], so a ticket from before a reset frees nothing after it. */
    private var generation = 0

    private val timer: ScheduledExecutorService by lazy {
        Executors.newSingleThreadScheduledExecutor { r -> Thread(r, "relay-dial-gate").apply { isDaemon = true } }
    }

    /**
     * Runs [start] with a slot's ticket once one is free and the stagger allows. Local and LAN [url]s run at once.
     * [start] must call [Ticket.release] when its socket opens or fails, or when it decides not to dial after all.
     */
    fun enter(url: String, start: (Ticket) -> Unit) {
        if (WebSocketClient.isLocalOrLanHost(url)) {
            start(FREE)
            return
        }
        synchronized(this) {
            if (inFlight >= MAX_IN_FLIGHT) {
                waiting.addLast(start)
                return
            }
            inFlight++
        }
        grant(start)
    }

    private fun grant(start: (Ticket) -> Unit) {
        val ticket = synchronized(this) { Ticket(this, generation) }
        val delayMs = synchronized(this) {
            val now = System.currentTimeMillis()
            val at = maxOf(now, nextStartMs)
            nextStartMs = at + STAGGER_MS
            at - now
        }
        timer.schedule({ ticket.release() }, delayMs + SLOT_TIMEOUT_MS, TimeUnit.MILLISECONDS)
        if (delayMs <= 0) {
            runStart(start, ticket)
        } else {
            timer.schedule({ runStart(start, ticket) }, delayMs, TimeUnit.MILLISECONDS)
        }
    }

    private fun runStart(start: (Ticket) -> Unit, ticket: Ticket) {
        try {
            start(ticket)
        } catch (t: Throwable) {
            ticket.release()
            throw t
        }
    }

    private fun leave(ticketGeneration: Int) {
        val next = synchronized(this) {
            if (ticketGeneration != generation) return
            val queued = waiting.removeFirstOrNull()
            if (queued == null) inFlight--
            queued
        } ?: return
        grant(next)
    }

    /** Slots in use and dials waiting, for tests and the traffic log. */
    @Synchronized
    fun load(): Pair<Int, Int> = inFlight to waiting.size

    @Synchronized
    internal fun resetForTest() {
        waiting.clear()
        inFlight = 0
        nextStartMs = 0L
        generation++
    }
}
