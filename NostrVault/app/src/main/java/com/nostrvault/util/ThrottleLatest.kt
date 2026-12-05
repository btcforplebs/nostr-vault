package com.nostrvault.util

import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.launch

/**
 * Runs [action] [periodMs] after a signal, then waits for the next one; the
 * signals that come meanwhile fold into one more run. A steady burst runs it
 * every [periodMs] or so instead of never: `collectLatest { delay(p) }`
 * restarted its wait on every signal, so a 1/s import burst held the Vault
 * list back until the burst ended (RT-4: 12 signals, first row at 12.5 s).
 */
suspend fun Flow<*>.throttleLatest(periodMs: Long, action: suspend () -> Unit) = coroutineScope {
    val pending = Channel<Unit>(Channel.CONFLATED)
    launch { collect { pending.trySend(Unit) } }
    for (signal in pending) {
        delay(periodMs)
        action()
    }
}
