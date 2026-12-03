package com.nostrvault.ui.screens.dm

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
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
 * Direct | Groups as the header's leading pill (Logen 4e43f3d9): the same pill
 * and menu as the Feed tab's feed picker (FeedTopBar, FeedPickerMenu), in the
 * same top-left spot. The pill names the open tab; a dot on it means the other
 * tab has unread, and the menu row with unread carries the dock menu's dot.
 */
@Composable
internal fun MessagesTabPicker(
    selected: MessagesTab,
    directUnread: Boolean,
    groupsUnread: Boolean,
    onSelect: (MessagesTab) -> Unit,
) {
    val colors = LocalNostrVaultColors.current
    var expanded by remember { mutableStateOf(false) }
    val unread = { tab: MessagesTab -> if (tab == MessagesTab.DIRECT) directUnread else groupsUnread }
    val otherUnread = MessagesTab.entries.any { it != selected && unread(it) }
    Box {
        GlassPill(
            horizontalArrangement = Arrangement.Start,
            modifier = Modifier
                .clip(CircleShape)
                .clickable(onClickLabel = "Switch Direct or Groups") { expanded = true }
                .semantics {
                    contentDescription = "Messages: ${selected.label}" + if (otherUnread) ", unread in the other tab" else ""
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
            MessagesTab.entries.forEach { tab ->
                DockHoldMenuRow(
                    spec = DockHoldRow(tab.icon, tab.label, current = tab == selected, hasNews = unread(tab)),
                    hovered = false,
                    onClick = { expanded = false; onSelect(tab) },
                )
            }
        }
    }
}
