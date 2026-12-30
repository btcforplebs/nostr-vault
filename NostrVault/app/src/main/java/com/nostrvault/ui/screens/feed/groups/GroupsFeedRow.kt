package com.nostrvault.ui.screens.feed.groups

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.groups.GroupsFeedPage
import com.nostrvault.data.model.groups.GroupsFeedSpot
import com.nostrvault.ui.navigation.DockHoldMenuRow
import com.nostrvault.ui.navigation.DockHoldRow
import com.nostrvault.ui.navigation.DockMenuDivider
import com.nostrvault.ui.navigation.DockMenuPopup
import com.nostrvault.ui.navigation.Screen
import com.nostrvault.ui.screens.groups.relayFeedIcon
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.OnAccent
import com.nostrvault.ui.theme.SecondaryGroupedBg
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.SuccessGreen
import com.nostrvault.util.CleanMode

/**
 * The row under the bar: only the feeds the chosen relay has, then "…" with
 * its special feeds, the Web of Trust choice and its page.
 */
@Composable
internal fun GroupsFeedRow(
    page: GroupsFeedPage, everyone: Boolean, onOpen: (GroupsFeedSpot) -> Unit, onToggleTrustScope: () -> Unit, onOpenGroups: (String) -> Unit,
) {
    val chips = rememberLazyListState()
    // The open one is in view, however narrow the screen.
    LaunchedEffect(page.spot, page.tabs) {
        val at = if (page.spot.feed != null) page.tabs.size else page.tabs.indexOf(page.spot.tab)
        val shown = chips.layoutInfo.visibleItemsInfo.any { it.index == at && it.offset >= 0 && it.offset + it.size <= chips.layoutInfo.viewportEndOffset }
        if (at >= 0 && !shown) chips.scrollToItem(at)
    }
    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth().padding(bottom = 6.dp)) {
        LazyRow(
            state = chips,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            contentPadding = PaddingValues(start = 16.dp, end = 8.dp),
            modifier = Modifier.weight(1f),
        ) {
            items(page.tabs, key = { it.name }) { tab ->
                Chip(tab.title, selected = page.spot.shows(tab), dot = page.hasDot(tab)) { onOpen(GroupsFeedSpot(tab)) }
            }
            page.spot.feed?.let { feed -> item(key = "feed") { Chip(CleanMode.shown(feed.title), selected = true, dot = false) {} } }
        }
        More(page, everyone, onOpen, onToggleTrustScope, onOpenGroups)
    }
}

@Composable
private fun Chip(title: String, selected: Boolean, dot: Boolean, onClick: () -> Unit) {
    val accent = LocalNostrVaultColors.current.primary
    // 48 dp to tap, 34 dp to see.
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .clip(CircleShape)
            .clickable(role = Role.Tab, onClick = onClick)
            .semantics {
                this.selected = selected
                if (dot) stateDescription = "Live now"
            }
            .heightIn(min = 48.dp),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            modifier = Modifier
                .background(if (selected) accent else SecondaryGroupedBg, CircleShape)
                .heightIn(min = 34.dp)
                .padding(horizontal = 14.dp),
        ) {
            Text(title, color = if (selected) OnAccent else SecondaryText, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
            if (dot) Box(Modifier.size(7.dp).background(if (selected) OnAccent else SuccessGreen, CircleShape))
        }
    }
}

@Composable
private fun More(
    page: GroupsFeedPage, everyone: Boolean, onOpen: (GroupsFeedSpot) -> Unit, onToggleTrustScope: () -> Unit, onOpenGroups: (String) -> Unit,
) {
    var open by remember { mutableStateOf(false) }
    Box(Modifier.padding(end = 16.dp)) {
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier.clip(CircleShape).clickable(role = Role.Button) { open = true }
                .semantics { contentDescription = "More" }.size(48.dp),
        ) {
            Box(Modifier.width(42.dp).heightIn(min = 34.dp).background(SecondaryGroupedBg, CircleShape), contentAlignment = Alignment.Center) {
                Icon(NostrVaultIcons.MoreFeeds, contentDescription = null, tint = SecondaryText, modifier = Modifier.size(20.dp))
            }
        }
        DockMenuPopup(expanded = open, onDismiss = { open = false }, closeLabel = "Close the menu", alignEnd = true) {
            page.feeds.forEach { feed ->
                DockHoldMenuRow(
                    DockHoldRow(relayFeedIcon(feed.kind), CleanMode.shown(feed.title), current = page.spot.feed == feed),
                    hovered = false,
                ) { open = false; onOpen(GroupsFeedSpot(feed = feed)) }
            }
            if (page.feeds.isNotEmpty()) DockMenuDivider()
            DockHoldMenuRow(DockHoldRow(NostrVaultIcons.TrustShield, "Web of Trust", current = !everyone), hovered = false) {
                open = false
                if (everyone) onToggleTrustScope()
            }
            DockHoldMenuRow(DockHoldRow(NostrVaultIcons.TrustOff, "Everyone", current = everyone), hovered = false) {
                open = false
                if (!everyone) onToggleTrustScope()
            }
            page.relay?.let { relay ->
                DockMenuDivider()
                DockHoldMenuRow(DockHoldRow(NostrVaultIcons.Info, "About ${CleanMode.shown(relay.name)}", current = false), hovered = false) {
                    open = false
                    onOpenGroups(Screen.GroupRelay.createRoute(relay.url))
                }
            }
        }
    }
}
