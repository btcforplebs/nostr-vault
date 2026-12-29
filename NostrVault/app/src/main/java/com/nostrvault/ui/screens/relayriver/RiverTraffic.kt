package com.nostrvault.ui.screens.relayriver

import com.nostrvault.data.remote.WebSocketClient
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.launch

/**
 * Notes arriving, as they arrive: it listens in on the connections the feed
 * already has open and counts each relay's EVENTs. It opens no connection and
 * asks for nothing, so with the feed's connections down it hears nothing and
 * the river's notes stop. iOS `RiverTraffic`.
 */
internal class RiverTraffic {
    private val counts = ConcurrentHashMap<String, Int>()
    private val listening = HashMap<WebSocketClient, Job>()

    /** Something came in since the last [take]. */
    val arrivals = Channel<Unit>(Channel.CONFLATED)

    /** Follows the feed's connections as they come and go. Call from one thread. */
    fun listen(clients: Map<String, WebSocketClient>, scope: CoroutineScope) {
        val now = clients.values.toSet()
        listening.keys.filter { it !in now }.forEach { listening.remove(it)?.cancel() }
        for ((url, client) in clients) {
            if (!url.startsWith("ws") || client in listening) continue
            val relay = RiverMap.key(url)
            // Off main, and as little as can be done: the socket's reader waits for its slowest collector.
            listening[client] = scope.launch(Dispatchers.Default) {
                client.messages.collect { if (it.startsWith(EVENT)) add(relay) }
            }
        }
    }

    fun add(relay: String) {
        counts.merge(relay, 1, Int::plus)
        arrivals.trySend(Unit)
    }

    fun stop() {
        listening.values.forEach { it.cancel() }
        listening.clear()
        counts.clear()
    }

    /** What arrived since last asked, by relay. */
    fun take(): Map<String, Int> = buildMap {
        for (relay in counts.keys) counts.remove(relay)?.let { put(relay, it) }
    }

    private companion object {
        const val EVENT = "[\"EVENT\""
    }
}
