package com.nostrvault.data.remote

import com.nostrvault.data.remote.WebSocketClient.ConnectionState
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Sends [frames] once this connection is open, and again on every new socket. A send right after
 * connect() was lost: a public relay's dial can wait its turn in [RelayDialGate], and until it
 * starts there is no socket to send on. Call it before or after connect(); cancel the job when done.
 */
internal fun RelayConnection.sendWhenOpen(scope: CoroutineScope, frames: List<String>): Job =
    scope.launch(start = CoroutineStart.UNDISPATCHED) {
        var sentOn: Int? = null
        combine(generation ?: flowOf(0), connectionState) { socket, state -> socket to state }.collect { (socket, state) ->
            if (state != ConnectionState.CONNECTED) {
                // Without a count of sockets, a drop is the sign that the next one is new.
                if (generation == null) sentOn = null
                return@collect
            }
            // Each socket once. False: it dropped just now, and the next one gets them.
            if (sentOn != socket && frames.all(::send)) sentOn = socket
        }
    }

/** After connect(): true once it is open, false when the dial failed or [timeoutMs] went by. */
internal suspend fun RelayConnection.opened(timeoutMs: Long): Boolean = withTimeoutOrNull(timeoutMs) {
    connectionState.first { it != ConnectionState.CONNECTING }
} == ConnectionState.CONNECTED
