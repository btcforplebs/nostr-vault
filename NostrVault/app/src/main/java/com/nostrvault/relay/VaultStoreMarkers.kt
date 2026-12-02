package com.nostrvault.relay

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update

/**
 * Engine lines saying the store changed under the Vault list without an inbox
 * line (haven-go vault_markers.go, #2929): a note by you or a whitelisted
 * account stored by the catch-up (from another client, a Mac, or a negentropy
 * sync), and the end of each catch-up round. The inbox tick only moved for
 * others' events tagging you, so the feed showed your own notes before the
 * Vault tab did. Apple: RelayLogParser.vaultStoreMarkers (#2932); change the
 * strings on every side together.
 *
 * Read from the log poller, not a socket, so it works while the live window
 * is down.
 */
object VaultStoreMarkers {
    val MARKERS = listOf("📤 owner note stored", "🔄 sync round done")

    fun matches(line: String): Boolean = MARKERS.any { line.contains(it) }

    private val _tick = MutableStateFlow(0L)

    /** Moves once per log poll that carried a marker: the Vault re-reads the store. */
    val tick: StateFlow<Long> = _tick.asStateFlow()

    /** Ticks if any of [lines] is a marker. */
    fun apply(lines: List<String>) {
        if (lines.any(::matches)) _tick.update { it + 1 }
    }
}
