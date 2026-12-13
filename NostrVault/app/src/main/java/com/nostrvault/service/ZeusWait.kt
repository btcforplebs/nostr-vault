package com.nostrvault.service

import kotlinx.coroutines.channels.BufferOverflow
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import java.util.concurrent.atomic.AtomicInteger

/**
 * "Open Zeus": Zeus answers NWC only while it is open. A zap or payment the
 * person made on a Zeus link that has no wallet reply after [HINT_DELAY_MS]
 * shows the Open Zeus pill (ui/notification/ZeusWaitPill). NWC requests are
 * ephemeral (kind 23194), so a closed Zeus never sees the first one: when the
 * app comes back to the front, [NWCService] publishes the same signed request
 * again (same event id, same invoice), only while no reply has come. It never
 * makes a new request, so it can't pay twice. Apple twin: Tory's Open Zeus in
 * NWCService.swift.
 */
class ZeusWait(private val hintDelayMs: Long = HINT_DELAY_MS) {
    private val waiting = AtomicInteger(0)
    private val _showing = MutableStateFlow(false)
    /** True while a Zeus payment is unanswered past the hint delay. */
    val showing: StateFlow<Boolean> = _showing.asStateFlow()

    private val _returns = MutableSharedFlow<Unit>(extraBufferCapacity = 1, onBufferOverflow = BufferOverflow.DROP_OLDEST)
    /** Each time the app comes back to the front while the pill shows. */
    val returns: SharedFlow<Unit> = _returns.asSharedFlow()

    /** Runs [block], one Zeus payment the person made, showing the pill while it is unanswered. */
    suspend fun <T> around(block: suspend () -> T): T = coroutineScope {
        waiting.incrementAndGet()
        val hint = launch {
            delay(hintDelayMs)
            _showing.value = true
        }
        try {
            block()
        } finally {
            hint.cancel()
            if (waiting.decrementAndGet() == 0) _showing.value = false
        }
    }

    /** The app came back to the front (the pill sees ON_START). Only counts while the pill shows. */
    fun appReturned() {
        if (_showing.value) _returns.tryEmit(Unit)
    }

    companion object {
        /** "A few seconds" with no reply before the pill shows. */
        const val HINT_DELAY_MS = 5_000L
        /** After coming back, how long the first request gets to be answered before it is sent again. */
        const val RETURN_GRACE_MS = 2_000L
        /** After a re-send, the answer gets at least this long (Apple: 30 s more). */
        const val AFTER_RESEND_MS = 30_000L
        /**
         * After a re-send, an error reply waits this long for a paid reply: a
         * Zeus that got both copies can pay the first and refuse the second as
         * already paid, and that refusal must not read as a failed payment.
         */
        const val ERROR_HOLD_MS = 10_000L
        /** Zeus's Android package, for the installed check and its launch intent. */
        const val PACKAGE = "app.zeusln.zeus"
        /** Zeus's own deep link scheme. */
        const val DEEP_LINK = "zeusln:"

        /** The app's one: [NWCService.payInvoice] feeds it, the pill lane reads it. */
        val shared = ZeusWait()
    }
}
