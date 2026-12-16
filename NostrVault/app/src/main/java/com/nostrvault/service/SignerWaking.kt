package com.nostrvault.service

import com.nostrvault.fips.FipsSignerLink
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

/**
 * "Waking your signer": a sign-in to a FIPS signer that is still waiting
 * after a few seconds. An awake signer answers in about a second; a locked
 * phone took ~40 s in the locked-phone test (Go waits 120 s for a mesh link,
 * haven-go nip46_connect_wait.go). iOS: NIP46Service.wakingSigner.
 */
object SignerWaking {
    const val HINT_DELAY_MS = 4_000L

    private val _waking = MutableStateFlow(false)
    val waking: StateFlow<Boolean> = _waking.asStateFlow()

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    /** Runs the blocking connect [block] for [bunkerUrl], raising the hint if it is a FIPS link that takes a while. */
    fun <T> around(bunkerUrl: String, block: () -> T): T {
        if (FipsSignerLink.parse(bunkerUrl) == null) return block()
        val hint = scope.launch {
            delay(HINT_DELAY_MS)
            _waking.value = true
        }
        try {
            return block()
        } finally {
            hint.cancel()
            _waking.value = false
        }
    }
}
