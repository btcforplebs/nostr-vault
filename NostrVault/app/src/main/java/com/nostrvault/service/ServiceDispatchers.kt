package com.nostrvault.service

import android.os.Looper
import android.os.Process
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.launch
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import kotlin.coroutines.CoroutineContext

/**
 * Where [FeedService] and [NostrService] run their work. Their scopes used to
 * be `Dispatchers.Main.immediate`, so every parse, merge, REQ build and
 * reconcile they launched held the main thread (3-5 s of stalls in the first
 * 30 s of a cold Following open on the emulator, 2026-12-11).
 *
 * Each service gets its own thread ([lane]): what it launches still runs one
 * at a time and in order, as it did on Main, so its own fields keep that
 * guarantee. The thread runs at display priority: on a shared, normal-priority
 * Default lane the Go engine's work starved it and the first notes came 6-8 s
 * later than on Main. The fields the UI side writes too (the note list's merge
 * queue, reaction tokens, mode caches) stay on Main through `mainScope` and
 * [onMainThread].
 *
 * Tests set [testWork] to the test dispatcher they pass to `setMain` before
 * building a service, and [reset] after, so `advanceUntilIdle` drives it (the
 * dispatcher itself, not `Dispatchers.Main`: work that resumes after
 * `resetMain` then lands on it instead of throwing into a later test).
 */
object ServiceDispatchers {
    @Volatile var testWork: CoroutineDispatcher? = null

    fun reset() { testWork = null }

    /**
     * A thread of its own for the service [name], one task at a time, in
     * order, at display priority. It ends after a minute idle and the next
     * task starts a new one (a service built in a test leaves no thread).
     */
    private fun lane(name: String): CoroutineDispatcher = ThreadPoolExecutor(
        1, 1, 60, TimeUnit.SECONDS, LinkedBlockingQueue(),
    ) { r ->
        Thread({ Process.setThreadPriority(Process.THREAD_PRIORITY_DISPLAY); r.run() }, name).apply { isDaemon = true }
    }.apply { allowCoreThreadTimeOut(true) }.asCoroutineDispatcher()

    /** The service [name]'s work dispatcher, held shut until its constructor ends ([ConstructionGate.open]). */
    fun gated(name: String): ConstructionGate = ConstructionGate(testWork ?: lane(name))

    /** True on the main thread, and in JVM tests (no Looper there), which run on one thread. */
    fun onMainThread(): Boolean = Looper.myLooper() == Looper.getMainLooper()
}

/**
 * Holds what a service launches while its constructor runs, then lets it go
 * in order. On Main.immediate a launch from `init` ran inside the constructor
 * and stopped at its first suspension; on a background thread it would run
 * beside the constructor and could read a field not assigned yet (the
 * #2766 crash, as a race). The service opens it in its last `init`.
 */
class ConstructionGate(private val inner: CoroutineDispatcher) : CoroutineDispatcher() {
    private val lock = Any()
    @Volatile private var open = false
    private val held = ArrayList<Pair<CoroutineContext, Runnable>>()

    // Shut: always queue. Open: as the inner dispatcher says (an unconfined
    // test dispatcher runs in place and refuses dispatch).
    override fun isDispatchNeeded(context: CoroutineContext): Boolean = !open || inner.isDispatchNeeded(context)

    override fun dispatch(context: CoroutineContext, block: Runnable) {
        synchronized(lock) {
            if (!open) { held += context to block; return }
        }
        inner.dispatch(context, block)
    }

    /**
     * Lets the held work go, in the order it was launched. Work that runs in
     * place (an unconfined test dispatcher) may launch more while this
     * drains; that is held and drained in the next round, still in order.
     */
    fun open() {
        while (true) {
            val batch = synchronized(lock) {
                if (held.isEmpty()) { open = true; return }
                held.toList().also { held.clear() }
            }
            for ((c, b) in batch) if (inner.isDispatchNeeded(c)) inner.dispatch(c, b) else b.run()
        }
    }
}

/** Runs [block] now when on Main, else queues it on Main: for the fields the UI side writes too. */
internal fun FeedService.onMain(block: () -> Unit) {
    if (ServiceDispatchers.onMainThread()) block() else mainScope.launch { block() }
}
