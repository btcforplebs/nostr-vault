package com.nostrvault.ui.theme

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

/**
 * One running move per object. Asking for a new one stops the old one where
 * it is on screen, so two never pull at the same thing; the new one is
 * written to start from there. Speeds stay in [Motion]; this only says who is
 * driving. iOS: FeedTapOpen, and MotionStage once the engine lands there.
 *
 * Main thread only, like everything it moves.
 */
class MotionStage {
    private val moves = HashMap<Any, Job>()

    fun isMoving(target: Any): Boolean = moves[target]?.isActive == true

    /**
     * Runs [move] as [target]'s one move. [onSettled] runs when it ends by
     * itself or its scope goes, but not when another move took its place:
     * what is on screen is that one's by then.
     */
    fun run(
        target: Any,
        scope: CoroutineScope,
        onSettled: () -> Unit = {},
        move: suspend CoroutineScope.() -> Unit,
    ): Job {
        // Off the books first, so its ending is not taken for the object settling.
        moves.remove(target)?.cancel()
        // Lazy, so it is on the books before its first line runs. The
        // completion handler runs even if the scope is already gone.
        val job = scope.launch(start = CoroutineStart.LAZY, block = move)
        moves[target] = job
        job.invokeOnCompletion {
            if (moves[target] === job) {
                moves.remove(target)
                onSettled()
            }
        }
        job.start()
        return job
    }
}

/**
 * Keeps showing the last value while something moves, then the newest: a
 * regroup landing in the middle of a tap would pull the rows from under it
 * (iOS FeedTapOpen.remaining).
 */
class MotionHold<T : Any> {
    private var shown: T? = null

    /** [isMoving] is read only when there is a change to hold back. */
    fun show(latest: T, isMoving: () -> Boolean): T {
        val now = shown
        if (now != null && now !== latest && isMoving()) return now
        shown = latest
        return latest
    }
}
