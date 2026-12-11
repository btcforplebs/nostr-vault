package com.nostrvault.service

import android.os.Looper
import android.os.SystemClock
import android.util.Log
import com.nostrvault.BuildConfig
import com.nostrvault.service.relayloading.LoadTiming
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Debug builds only: how long the main thread is held by each message in the
 * first [WINDOW_MS] after the process starts (cold Following open), for the
 * service-scope bench (tag LoadTiming). Counts messages over 16/50/100 ms,
 * the total and the worst, and names the five worst by what they dispatched
 * (a coroutine shows its continuation's class, so the code that stalled),
 * and splits the stalled time into service code, frames and the rest, with
 * every service message's time (any length) summed by the code that held Main.
 */
internal object MainStallWatch {
    private const val TAG = "LoadTiming"
    private const val WINDOW_MS = 30_000L
    private const val FRAME_MS = 16L
    private val started = AtomicBoolean(false)

    fun start() {
        if (!BuildConfig.DEBUG || !started.compareAndSet(false, true)) return
        val looper: Looper = Looper.getMainLooper() ?: return // JVM tests have none
        var begin = 0L
        var what = ""
        var over16 = 0; var over50 = 0; var over100 = 0; var total = 0L; var max = 0L
        val worst = ArrayList<Pair<Long, String>>()
        // Where the stalled time went: this app's services, drawing frames, the rest.
        var service = 0L; var frames = 0L; var other = 0L
        // The service time by the code that held Main (a continuation's class).
        val bySource = HashMap<String, Long>()
        var serviceAll = 0L; var serviceMsgs = 0
        looper.setMessageLogging { line ->
            if (line.startsWith(">>>>> Dispatching")) {
                begin = SystemClock.uptimeMillis(); what = line
                return@setMessageLogging
            }
            if (!line.startsWith("<<<<< Finished") || begin == 0L) return@setMessageLogging
            val took = SystemClock.uptimeMillis() - begin
            begin = 0L
            // Every message of service code counts here, short or long: batching
            // turns many short hops into a few longer ones.
            if ("com.nostrvault.service" in what) {
                val src = what.substringAfter("Continuation at ", what.substringAfter("} ")).substringBefore("(").take(120)
                bySource[src] = (bySource[src] ?: 0L) + took
                serviceAll += took; serviceMsgs++
            }
            if (took > FRAME_MS) {
                over16++; total += took; if (took > max) max = took
                if (took > 50) over50++
                if (took > 100) over100++
                when {
                    "com.nostrvault.service" in what -> service += took
                    "Choreographer" in what -> frames += took
                    else -> other += took
                }
                worst += took to what.substringAfter("Dispatching to ").take(200)
                worst.sortByDescending { it.first }
                if (worst.size > 5) worst.removeAt(worst.lastIndex)
            }
            if (LoadTiming.sinceStart() >= WINDOW_MS) {
                looper.setMessageLogging(null)
                Log.i(TAG, "main stalls first ${WINDOW_MS / 1000}s: >16ms=$over16 >50ms=$over50 >100ms=$over100 total=${total}ms max=${max}ms service=${service}ms frames=${frames}ms other=${other}ms")
                worst.forEach { (ms, w) -> Log.i(TAG, "main stall ${ms}ms: $w") }
                Log.i(TAG, "main service all msgs: ${serviceAll}ms in $serviceMsgs messages, groups=${bySource.filterKeys { ".groups." in it }.values.sum()}ms")
                bySource.entries.sortedByDescending { it.value }.take(8)
                    .forEach { (src, ms) -> Log.i(TAG, "main service ${ms}ms: $src") }
            }
        }
    }
}
