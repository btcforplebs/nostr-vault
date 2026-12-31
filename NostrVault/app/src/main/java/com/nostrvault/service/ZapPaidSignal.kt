package com.nostrvault.service

import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.asSharedFlow

/**
 * Zaps whose receipt proved them paid after the wallet went quiet
 * ([ZapConfirm]). The zap storm listens, so a late "Zapped" gets its storm
 * too (Zapathon mode, Logen 2026-12-31). Carries the note id, or "" for a
 * profile zap. Zaps the wallet confirmed at once are struck by their screen.
 */
object ZapPaidSignal {
    private val paid = MutableSharedFlow<String>(extraBufferCapacity = 64)
    val events: SharedFlow<String> = paid.asSharedFlow()

    /** Safe from any thread; never waits. */
    fun paidLater(noteId: String) {
        paid.tryEmit(noteId)
    }
}
