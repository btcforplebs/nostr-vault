package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.groups.RelayPageGroup
import com.nostrvault.ui.components.LiveCountPill
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.SeparatorColor
import com.nostrvault.util.CleanMode
import com.nostrvault.util.RelativeTime

/**
 * A group on a relay's page; a tap opens the group's own page. "Last active"
 * shows for open groups only. Apple twin: Views/Groups/GroupRelayGroupsSection.swift.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun GroupRelayGroupCard(
    name: String,
    /** Null until the group's details are in. */
    group: RelayPageGroup?,
    joined: Boolean,
    onClick: () -> Unit,
) {
    val colors = LocalNostrVaultColors.current
    GroupPageCard {
        Column(Modifier.clickable(role = Role.Button, onClickLabel = "Open group page", onClick = onClick).padding(14.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                GroupPicture(group?.info?.pictureUrl, 48.dp)
                Column(Modifier.weight(1f).padding(start = 14.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(
                            CleanMode.shown(name), color = PrimaryText, fontSize = 15.sp, fontWeight = FontWeight.SemiBold,
                            maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false),
                        )
                        val talking = group?.voice?.size ?: 0
                        if (talking > 0) LiveCountPill(talking)
                    }
                    group?.info?.about?.lines()?.filter { it.isNotBlank() }?.joinToString(" ")?.takeIf { it.isNotEmpty() }?.let {
                        Text(CleanMode.shown(it), color = SecondaryText, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 4.dp))
                    }
                }
                if (joined) Text(
                    "Joined", color = colors.primaryText, fontSize = 12.sp, fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.padding(start = 8.dp).background(colors.primary.copy(alpha = 0.14f), CircleShape).padding(horizontal = 8.dp, vertical = 3.dp),
                )
            }
            if (group != null) {
                HorizontalDivider(Modifier.padding(vertical = 11.dp), color = SeparatorColor)
                Row(verticalAlignment = Alignment.CenterVertically) {
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(14.dp), modifier = Modifier.weight(1f)) {
                        val members = group.members
                        GroupPageFact(if (members == null) "Members hidden" else if (members == 1) "1 member" else "$members members", NostrVaultIcons.People)
                        if (group.info.isClosed) GroupPageFact("Invite only", NostrVaultIcons.Lock) else GroupPageFact("Open", NostrVaultIcons.LockOpen)
                        if (group.info.isPrivate) GroupPageFact("Private", NostrVaultIcons.TrustOff)
                    }
                    val at = group.lastAt
                    if (at != null) {
                        val ago = RelativeTime.numeric(at, System.currentTimeMillis() / 1000)
                        Text(
                            ago, color = SecondaryText, fontSize = 13.sp, maxLines = 1,
                            modifier = Modifier.padding(start = 8.dp).semantics { contentDescription = "Last active $ago" },
                        )
                    }
                }
            }
        }
    }
}
