package com.nostrvault.ui.screens.settings

/**
 * Relay speeds from the last few minutes, kept for the whole app: reopening Settings > Relays shows
 * them at once and probes only the relays with no fresh speed, instead of opening a socket to every
 * relay on every visit (perf review 2026-11-28 #4). A relay that didn't answer is kept for less
 * time, so a fixed one turns green soon.
 */
object RelayProbeCache {
    const val ANSWERED_MS = 5 * 60_000L
    const val UNREACHABLE_MS = 60_000L

    private data class Timed(val result: RelayProbeResult, val at: Long)

    private val byKey = HashMap<String, Timed>()

    /** Remembers [result] for [key]; a probe still running is not a result. */
    @Synchronized
    fun put(key: String, result: RelayProbeResult, now: Long = System.currentTimeMillis()) {
        if (result is RelayProbeResult.Probing) return
        byKey[key] = Timed(result, now)
    }

    /** Every fresh speed, by relay key. */
    @Synchronized
    fun fresh(now: Long = System.currentTimeMillis()): Map<String, RelayProbeResult> {
        byKey.entries.removeAll { (_, t) -> now - t.at >= ttl(t.result) }
        return byKey.mapValues { it.value.result }
    }

    @Synchronized
    fun clear() = byKey.clear()

    private fun ttl(result: RelayProbeResult) = if (result is RelayProbeResult.Unreachable) UNREACHABLE_MS else ANSWERED_MS
}
