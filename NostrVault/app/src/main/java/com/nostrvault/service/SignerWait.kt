package com.nostrvault.service

import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import java.util.concurrent.atomic.AtomicInteger

/**
 * "Waiting for your signer…": a bunker sign the person asked for (a post, a reaction) still unanswered after
 * [HINT_DELAY_MS] shows the pill, so a slow approval reads as waiting, not broken. A quick auto-approve never shows it,
 * and background requests (relay AUTH, DM backlog) never count. Apple: NIP46Service.waitingForSigner +
 * SignerWaitPill (signerWaitHintDelay 3 s); web shows the same words on the busy button.
 */
class SignerWait(private val hintDelayMs: Long = HINT_DELAY_MS) {
    private val waiting = AtomicInteger(0)
    private val _showing = MutableStateFlow(false)
    val showing: StateFlow<Boolean> = _showing.asStateFlow()

    /** Runs [block], one signer request the person made, showing the pill while it is slow. */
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

    companion object {
        const val HINT_DELAY_MS = 3_000L
        /** The app's one: [NIP46Service.signEvent] feeds it, the pill lane reads it. */
        val shared = SignerWait()
    }
}
