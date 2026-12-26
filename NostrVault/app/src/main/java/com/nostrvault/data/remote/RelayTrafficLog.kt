package com.nostrvault.data.remote

import android.util.Log

/**
 * Counts what the app sends to each relay, so a flood can be traced to the
 * relay and the feature behind it. On a slow phone link (Moto, 12-11) a
 * few REQs of hundreds of KB sat unsent for seconds while everything else
 * on the link timed out. Every [WINDOW_MS] it logs the relays this app sent
 * the most REQ bytes to and how many sockets it dialled. A single REQ over
 * [BIG_REQ_BYTES] is logged on its own, with its subscription id (which
 * names the feature) and how many authors/ids it asks for.
 */
object RelayTrafficLog {
    private const val TAG = "RelayTraffic"
    internal const val WINDOW_MS = 10_000L
    internal const val BIG_REQ_BYTES = 16 * 1024

    private class Tally(var reqs: Int = 0, var reqBytes: Long = 0, var dials: Int = 0, var redials: Int = 0)

    private val tallies = HashMap<String, Tally>()

    /** REQ bytes and count to public relays by feature: the subscription id without its random tail. */
    private val features = HashMap<String, LongArray>()
    private var windowStartMs = 0L

    /** A frame [url] is about to be sent; only REQs are counted. */
    fun sent(url: String, frame: String) {
        if (!frame.startsWith("[\"REQ\"")) return
        val bytes = frame.length
        if (bytes >= BIG_REQ_BYTES) {
            val sub = frame.substringAfter("[\"REQ\",\"", "").substringBefore('"').take(40)
            Log.i(TAG, "big REQ $bytes B to $url sub=$sub authors=${count(frame, "\"authors\"")} ids=${count(frame, "\"ids\"")}")
        }
        if (!WebSocketClient.isLocalOrLanHost(url)) {
            val feature = featureOf(frame.substringAfter("[\"REQ\",\"", "").substringBefore('"'))
            synchronized(this) { features.getOrPut(feature) { LongArray(2) }.let { it[0] += bytes; it[1]++ } }
        }
        record(url) { it.reqs++; it.reqBytes += bytes }
    }

    /** A socket to [url] is being dialled; [redial]: by a client whose socket dropped, not a new one. */
    fun dialled(url: String, redial: Boolean) = record(url) { it.dials++; if (redial) it.redials++ }

    private fun record(url: String, change: (Tally) -> Unit) {
        val now = System.currentTimeMillis()
        val report = synchronized(this) {
            change(tallies.getOrPut(url) { Tally() })
            if (windowStartMs == 0L) windowStartMs = now
            if (now - windowStartMs < WINDOW_MS) return
            val top = tallies.entries.sortedByDescending { it.value.reqBytes }.take(6)
            val dials = tallies.values.sumOf { it.dials }
            val bytes = tallies.values.sumOf { it.reqBytes }
            val redials = tallies.values.sumOf { it.redials }
            val (inFlight, queued) = RelayDialGate.load()
            val byFeature = features.entries.sortedByDescending { it.value[0] }.take(5)
                .joinToString { "${it.key} ${it.value[0]}B/${it.value[1]}" }
            tallies.clear()
            features.clear()
            windowStartMs = now
            "last ${WINDOW_MS / 1000}s: $bytes REQ B, $dials dials ($redials redials), gate $inFlight/$queued; " +
                top.joinToString { "${it.key} ${it.value.reqBytes}B/${it.value.reqs}req/${it.value.dials}dial" } +
                "; public by feature: $byFeature"
        }
        Log.i(TAG, report)
    }

    /** [subId] without a trailing random or numeric part: "feed-fill-2f1185f5" -> "feed-fill". */
    internal fun featureOf(subId: String): String =
        subId.replace(Regex("[-_:]?[0-9a-f]{6,}$"), "").replace(Regex("[-_:]?\\d+$"), "").take(32).ifEmpty { "?" }

    /** Roughly how many strings the first [key] array in [frame] holds. */
    private fun count(frame: String, key: String): Int {
        val start = frame.indexOf(key).takeIf { it >= 0 } ?: return 0
        val open = frame.indexOf('[', start).takeIf { it >= 0 } ?: return 0
        val close = frame.indexOf(']', open).takeIf { it >= 0 } ?: return 0
        return frame.substring(open, close).count { it == ',' } + 1
    }
}
