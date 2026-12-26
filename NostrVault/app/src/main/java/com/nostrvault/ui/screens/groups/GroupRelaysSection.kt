package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.groups.GroupList10009
import com.nostrvault.data.model.groups.GroupRelay
import com.nostrvault.service.groups.RelayPageStore
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.TertiaryText
import com.nostrvault.util.CleanMode

/**
 * "Your group relays" under the Groups list: each relay your groups are on,
 * and the way to its page. Name and picture come from what the group's own
 * connection already read; nothing more is asked for this.
 * Apple twin: Views/Groups/GroupRelaysSection.swift.
 */
internal fun LazyListScope.groupRelaysSection(entries: List<GroupList10009.Entry>, pages: Map<String, RelayPageStore.Entry>, onRelay: (String) -> Unit) {
    val relays = GroupRelay.list(entries.map { it.ref })
    if (relays.isEmpty()) return
    item(key = "group-relays") {
        Column(Modifier.padding(start = 16.dp, end = 16.dp, top = 26.dp)) {
            GroupPageSection("Your group relays") {
                GroupPageCard {
                    relays.forEachIndexed { i, relay ->
                        if (i > 0) GroupPageDivider()
                        RelayRow(relay, pages[relay.url]) { onRelay(relay.url) }
                    }
                }
            }
        }
    }
}

@Composable
private fun RelayRow(relay: GroupRelay, page: RelayPageStore.Entry?, onClick: () -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.fillMaxWidth().clickable(role = Role.Button, onClickLabel = "Open relay page", onClick = onClick).padding(horizontal = 14.dp, vertical = 12.dp),
    ) {
        GroupPicture(page?.info?.iconUrl, 36.dp, NostrVaultIcons.SettingsMediaServers)
        Column(Modifier.weight(1f).padding(horizontal = 12.dp)) {
            Text(
                CleanMode.shown(RelayPageStore.name(relay.url, page?.info)), color = PrimaryText, fontSize = 15.sp, fontWeight = FontWeight.SemiBold,
                maxLines = 1, overflow = TextOverflow.Ellipsis,
            )
            Text(relay.line, color = SecondaryText, fontSize = 13.sp, maxLines = 1, modifier = Modifier.padding(top = 3.dp))
        }
        Icon(NostrVaultIcons.Navigate, contentDescription = null, tint = TertiaryText, modifier = Modifier.size(18.dp))
    }
}
