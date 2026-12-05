package com.nostrvault.ui.screens.dashboard

import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.runtime.Stable
import androidx.compose.runtime.saveable.Saver
import androidx.compose.runtime.saveable.listSaver
import com.nostrvault.data.model.VaultViewMode

/**
 * The Vault relay half's scroll positions, one per page (V-D4): Notes, Likes,
 * Zaps, Bookmarks and Followers each keep their own place, so a switch opens
 * the page where it was left rather than at the last page's offset over
 * different rows. Saved with the screen like rememberLazyListState.
 */
@Stable
internal class VaultListStates(make: (VaultViewMode) -> LazyListState) {
    private val states = VaultViewMode.entries.associateWith(make)

    operator fun get(mode: VaultViewMode): LazyListState = states.getValue(mode)

    /** Every page's state, in [VaultViewMode] order. */
    val all: List<LazyListState> get() = VaultViewMode.entries.map(::get)

    companion object {
        val Saver: Saver<VaultListStates, *> = listSaver(
            save = { s -> s.all.flatMap { listOf(it.firstVisibleItemIndex, it.firstVisibleItemScrollOffset) } },
            restore = { saved ->
                VaultListStates { mode ->
                    LazyListState(saved.getOrElse(mode.ordinal * 2) { 0 }, saved.getOrElse(mode.ordinal * 2 + 1) { 0 })
                }
            },
        )
    }
}
