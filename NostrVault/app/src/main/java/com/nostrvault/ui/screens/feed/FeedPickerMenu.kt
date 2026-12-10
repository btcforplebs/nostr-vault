package com.nostrvault.ui.screens.feed

import androidx.compose.runtime.Composable
import com.nostrvault.data.model.FeedMode
import com.nostrvault.ui.navigation.DockHoldMenuRow
import com.nostrvault.ui.navigation.DockHoldRow
import com.nostrvault.ui.navigation.DockMenuDivider
import com.nostrvault.ui.navigation.DockMenuPopup
import com.nostrvault.ui.navigation.FeedTabPicker
import com.nostrvault.ui.theme.NostrVaultIcons

/**
 * The feed list under the header's feed pill: the same card, rows, type,
 * dim and spring as the menu you get holding the Feed tab in the dock
 * (DockMenuPopup, DockHoldMenuRow), so the two stay matched. It grows down
 * from the pill's corner. The starred feeds, More feeds, then Dashboard.
 * Logen 2026-11-18: "should look the same as the dock hold menu".
 */
@Composable
internal fun FeedPickerMenu(
    expanded: Boolean,
    onDismiss: () -> Unit,
    modes: List<FeedMode>,
    current: FeedMode,
    onPick: (FeedMode) -> Unit,
    onOpenDashboard: () -> Unit,
    onMoreFeeds: () -> Unit,
) {
    DockMenuPopup(expanded = expanded, onDismiss = onDismiss, closeLabel = "Close feed list") {
        val pick = { action: () -> Unit -> { onDismiss(); action() } }
        modes.forEach { mode ->
            DockHoldMenuRow(
                spec = DockHoldRow(mode.icon, mode.displayName, current = mode == current),
                hovered = false,
                onClick = pick { onPick(mode) },
            )
        }
        // Last of the feeds, as in the dock hold menu: every feed, to open or
        // star (at most ten are listed above; the card scrolls when they don't fit).
        DockHoldMenuRow(
            spec = DockHoldRow(NostrVaultIcons.MoreFeeds, FeedTabPicker.MORE_LABEL, current = false),
            hovered = false,
            onClick = pick(onMoreFeeds),
        )
        DockMenuDivider()
        // Your network's day. Activity only; feed settings are in Settings > Feed.
        DockHoldMenuRow(
            spec = DockHoldRow(NostrVaultIcons.GridLayout, "Dashboard", current = false),
            hovered = false,
            onClick = pick(onOpenDashboard),
        )
    }
}
