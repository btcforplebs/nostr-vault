package com.nostrvault.ui.navigation

import androidx.compose.runtime.Composable
import androidx.compose.runtime.Stable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import com.nostrvault.data.model.FeedMenuSettings
import com.nostrvault.data.model.FeedMode
import com.nostrvault.ui.screens.feed.icon
import com.nostrvault.ui.theme.NostrVaultIcons
import kotlinx.coroutines.flow.MutableStateFlow

/**
 * Hold the Feed tab, slide onto a feed, let go: that feed opens. Let go
 * anywhere else and it cancels; a plain tap is still the Feed tab. The
 * gesture and the menu are the shared dock engine ([DockHoldMenu]); this is
 * the Feed's side of it. iOS: FeedHoldPicker.swift (#239, #1505).
 */
/** A row in the Feed hold menu: a starred feed, or the last row, More feeds. */
sealed interface FeedPick {
    data class Feed(val mode: FeedMode) : FeedPick
    data object More : FeedPick
}

@Stable
object FeedTabPicker {
    /** The menu, lined up with the Feed tab's left edge. */
    val menu = DockHoldMenu<FeedPick>()

    val isOpen: Boolean get() = menu.isOpen

    /** The feed on screen, reported by the feed; drives the checkmark. */
    var shownMode by mutableStateOf<FeedMode?>(null)

    /**
     * A pick waiting for the feed screen to apply it. The feed's mode lives in
     * its own ViewModel, which may not exist yet when the pick is made from
     * another tab, so it is held here until the feed takes it.
     */
    val request = MutableStateFlow<FeedMode?>(null)

    /** More feeds was picked: the feed screen opens the full list, as for [request]. */
    val moreRequest = MutableStateFlow(false)

    /** The starred feeds in the reader's order, then More feeds. */
    fun rows(modes: List<FeedMode> = FeedMenuSettings.menuModes()): List<FeedPick> =
        modes.map { FeedPick.Feed(it) } + FeedPick.More

    const val MORE_LABEL = "More feeds"

    /** Hands [pick] to the feed screen, which applies it now or once it is back on screen. */
    fun send(pick: FeedPick) {
        when (pick) {
            is FeedPick.Feed -> request.value = pick.mode
            FeedPick.More -> moreRequest.value = true
        }
    }
}

/** The row under [point], with 12dp-ish horizontal slack (kept for the hit test). */
internal fun feedModeAt(rows: Map<FeedPick, Rect>, point: Offset, slackPx: Float = 36f): FeedPick? =
    dockRowAt(rows, point, slackPx, 0f)

/** The Feed menu, over the whole window above the bar. */
@Composable
fun FeedTabPickerOverlay(
    onPick: (FeedPick) -> Unit,
    modifier: Modifier = Modifier,
) {
    // Subscribed, so an edit shows the next time the menu opens.
    val menuStored by FeedMenuSettings.stored.collectAsState()
    val rows = remember(menuStored) { FeedTabPicker.rows(FeedMenuSettings.menuModes(menuStored)) }
    DockHoldMenuOverlay(
        menu = FeedTabPicker.menu,
        items = rows,
        row = { pick ->
            when (pick) {
                is FeedPick.Feed -> DockHoldRow(pick.mode.icon, pick.mode.displayName, current = FeedTabPicker.shownMode == pick.mode)
                FeedPick.More -> DockHoldRow(NostrVaultIcons.MoreFeeds, FeedTabPicker.MORE_LABEL, current = false)
            }
        },
        closeLabel = "Close feed list",
        onPick = onPick,
        modifier = modifier,
    )
}
