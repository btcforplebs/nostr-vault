package com.nostrvault.service.relayloading

import android.os.Process
import android.os.SystemClock
import android.util.Log
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Timing lines for the relay-loading bench (lane D-L): the same test runs
 * before and after on one emulator and reads these from logcat (tag
 * LoadTiming). Cheap: a clock read and, a few times per process, a log line.
 */
object LoadTiming {
    private const val TAG = "LoadTiming"
    private val firstFeed = AtomicBoolean(false)
    private val marks = longArrayOf(5_000, 10_000, 20_000)
    private val marked = BooleanArray(marks.size)

    /** Milliseconds since this process started. */
    fun sinceStart(): Long = SystemClock.elapsedRealtime() - Process.getStartElapsedRealtime()

    /** The feed published [count] notes from its sockets, with [sockets] feed sockets open. */
    fun feedPublished(count: Int, sockets: Int) {
        val t = sinceStart()
        if (firstFeed.compareAndSet(false, true)) Log.i(TAG, "feed first notes at $t ms n=$count sockets=$sockets")
        synchronized(marked) {
            for (i in marks.indices) {
                if (!marked[i] && t >= marks[i]) {
                    marked[i] = true
                    Log.i(TAG, "feed at ${marks[i] / 1000}s: n=$count sockets=$sockets (t=$t ms)")
                }
            }
        }
    }

    /** A thread open's answer: [replies] notes, [sinceOpenMs] after the open. */
    fun threadAnswer(id: String, replies: Int, sinceOpenMs: Long) {
        Log.i(TAG, "thread ${id.take(8)} answer +$sinceOpenMs ms replies=$replies")
    }
}
