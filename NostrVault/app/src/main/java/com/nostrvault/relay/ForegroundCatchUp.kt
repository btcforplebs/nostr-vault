package com.nostrvault.relay

/**
 * RT-5: coming back to the app asks the engine for a catch-up round, on any
 * tab: before, only the Vault tab re-read what came while away, and nothing
 * asked the relays, so after Doze a mention the live subscription missed
 * waited for the hourly round. The launch's first start does not ask (the
 * engine's own first round covers it); the engine also spaces rounds 60 s.
 */
class ForegroundCatchUp(private val request: () -> Unit) {
    private var startedBefore = false

    /** From [AppForegroundReporter]: true when the app comes on screen. */
    @Synchronized
    fun onForeground(on: Boolean) {
        if (!on) return
        if (startedBefore) request()
        startedBefore = true
    }
}
