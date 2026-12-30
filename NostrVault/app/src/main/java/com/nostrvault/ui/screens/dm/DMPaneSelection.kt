package com.nostrvault.ui.screens.dm

import androidx.lifecycle.SavedStateHandle
import kotlinx.coroutines.flow.StateFlow

/**
 * The conversation open in the wide-screen right pane, kept with the account
 * that picked it. Another account never gets it: an opened thread marks
 * itself read, so showing it after a switch would clear an unread the new
 * account hasn't seen. Saved state, so it outlives the process like the
 * `rememberSaveable` it replaces.
 */
internal class DMPaneSelection(
    private val state: SavedStateHandle,
    /** Names it in the saved state: the open conversation, or the open relay of Messages. */
    name: String = "dm_pane",
    private val activeAccount: () -> String,
) {
    private val ownerKey = "${name}_owner"
    private val pickKey = "${name}_pubkey"

    /** Emits on every pick and clear, for recomposition; read [current] for the value. */
    val changes: StateFlow<String?> = state.getStateFlow(pickKey, null)

    fun select(pubkey: String) {
        state[ownerKey] = activeAccount()
        state[pickKey] = pubkey
    }

    /** Set to null rather than removed: removing a key detaches [changes]. */
    fun clear() {
        state[ownerKey] = null
        state[pickKey] = null
    }

    /** The picked pubkey, or null when nothing is picked or another account picked it. */
    fun current(): String? =
        state.get<String>(pickKey)?.takeIf { state.get<String>(ownerKey) == activeAccount() }
}
