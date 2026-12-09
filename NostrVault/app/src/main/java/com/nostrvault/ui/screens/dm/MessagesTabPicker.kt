package com.nostrvault.ui.screens.dm

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.components.GlassPill
import com.nostrvault.ui.navigation.DockHoldMenuRow
import com.nostrvault.ui.navigation.DockHoldRow
import com.nostrvault.ui.navigation.DockMenuPopup
import com.nostrvault.ui.navigation.MessagesDockMenu
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText

/** Each tab's glyph, in the picker pill and its menu. */
internal val MessagesTab.icon: ImageVector
    get() = when (this) {
        MessagesTab.DIRECT -> NostrVaultIcons.Messages
        MessagesTab.GROUPS -> NostrVaultIcons.Groups
    }

/**
 * The header's leading pill (Logen 4e43f3d9): the same pill as the Feed tab's
 * feed picker (FeedTopBar), in the same top-left spot, naming the open list. A
 * dot on it means the other list has unread. Its menu (Logen 079b2e26, Apple
 * #3012) lists DM, then each joined group (a red dot when unread, a bell-slash
 * when muted), then All groups: the dock's Messages rows ([MessagesDockMenu]).
 */
@Composable
internal fun MessagesTabPicker(
    selected: MessagesTab,
    directUnread: Boolean,
    groupsUnread: Boolean,
    /** Joined groups in list order; [MessagesDockMenu.GroupRow.unread] is already false for a muted one. */
    groups: List<MessagesDockMenu.GroupRow>,
    muted: Set<GroupRef>,
    onPick: (MessagesDockMenu.Pick) -> Unit,
) {
    val colors = LocalNostrVaultColors.current
    var expanded by remember { mutableStateOf(false) }
    val otherUnread = if (selected == MessagesTab.DIRECT) groupsUnread else directUnread
    Box {
        GlassPill(
            horizontalArrangement = Arrangement.Start,
            modifier = Modifier
                .clip(CircleShape)
                .clickable(onClickLabel = "Open DM or a group") { expanded = true }
                .semantics {
                    contentDescription = "Messages: ${selected.label}" + if (otherUnread) ", unread elsewhere" else ""
                },
        ) {
            Box(Modifier.size(30.dp), contentAlignment = Alignment.Center) {
                Icon(selected.icon, contentDescription = null, tint = PrimaryText, modifier = Modifier.size(18.dp))
            }
            Spacer(Modifier.width(6.dp))
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    text = selected.label,
                    color = PrimaryText,
                    fontSize = 17.sp,
                    fontWeight = FontWeight.Bold,
                    maxLines = 1,
                )
                Spacer(Modifier.width(2.dp))
                Icon(NostrVaultIcons.ChevronDown, contentDescription = null, tint = PrimaryText, modifier = Modifier.size(16.dp))
                if (otherUnread) {
                    Spacer(Modifier.width(4.dp))
                    Box(Modifier.size(8.dp).background(colors.primary, CircleShape))
                }
                Spacer(Modifier.width(6.dp))
            }
        }

        DockMenuPopup(expanded = expanded, onDismiss = { expanded = false }, closeLabel = "Close Messages list") {
            val rows = MessagesDockMenu.topBarItems(
                directUnread = directUnread,
                groups = groups,
                showingDirect = selected == MessagesTab.DIRECT,
                showingGroups = selected == MessagesTab.GROUPS,
            )
            val mutedIds = muted.mapTo(HashSet()) { MessagesDockMenu.GROUP_PREFIX + it.canonicalId }
            val refs = groups.map { it.ref }
            // Every group is listed; past about two thirds of the screen the rows scroll.
            val maxHeight = (LocalConfiguration.current.screenHeightDp * 2 / 3).dp
            Column(Modifier.heightIn(max = maxHeight).verticalScroll(rememberScrollState())) {
                rows.forEach { row ->
                    val icon = when {
                        row.id == MessagesDockMenu.DIRECT_ID -> MessagesTab.DIRECT.icon
                        row.id == MessagesDockMenu.ALL_GROUPS_ID -> MessagesTab.GROUPS.icon
                        row.id in mutedIds -> NostrVaultIcons.NotificationsMuted
                        else -> NostrVaultIcons.Groups
                    }
                    DockHoldMenuRow(
                        spec = DockHoldRow(
                            icon, row.title, current = row.current, hasNews = row.unread, dividerBelow = row.dividerBelow,
                            newsLabel = "Unread", muted = row.id in mutedIds,
                        ),
                        hovered = false,
                        onClick = {
                            expanded = false
                            MessagesDockMenu.pick(row.id, refs)?.let(onPick)
                        },
                    )
                }
            }
        }
    }
}
