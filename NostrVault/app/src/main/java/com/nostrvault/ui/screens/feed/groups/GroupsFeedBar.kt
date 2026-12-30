package com.nostrvault.ui.screens.feed.groups

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.groups.GroupsFeedPage
import com.nostrvault.ui.navigation.DockHoldMenuRow
import com.nostrvault.ui.navigation.DockHoldRow
import com.nostrvault.ui.navigation.DockMenuDivider
import com.nostrvault.ui.navigation.DockMenuPopup
import com.nostrvault.ui.navigation.RelayChatsVisit
import com.nostrvault.ui.navigation.Screen
import com.nostrvault.ui.screens.groups.GroupPicture
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.SeparatorColor
import com.nostrvault.util.CleanMode

/** How the bar fits beside the feed's own pill. */
internal object GroupsFeedBarFit {
    /** Widest the relay's name gets. */
    const val NAME_DP = 150f
    /** Chats keeps its word while the relay's name still has room for about 100 dp of itself. */
    fun showsChatsWord(roomDp: Float, fontScale: Float): Boolean = roomDp >= 92f + 138f * fontScale
}

/**
 * The Groups feed's controls in the top bar: which relay, and Chats, which
 * goes to that relay's chats (they have a Feed button in the same spot).
 * Narrow screens drop the word Chats, then shorten the relay's name.
 */
@Composable
internal fun GroupsFeedBar(viewModel: GroupsFeedViewModel, onOpenGroups: (String) -> Unit) {
    val page by viewModel.page.collectAsState()
    val relay = page.relay ?: return
    val scale = LocalDensity.current.fontScale
    BoxWithConstraints {
        val word = GroupsFeedBarFit.showsChatsWord(maxWidth.value, scale)
        Row(verticalAlignment = Alignment.CenterVertically) {
            // Weighted, so the name takes what Chats leaves.
            Box(Modifier.weight(1f, fill = false)) { RelayChip(relay, page.relays, viewModel::open, onOpenGroups) }
            Box(Modifier.width(1.dp).height(20.dp).background(SeparatorColor))
            ChatsButton(relay, page.hasUnread, word)
        }
    }
}

/** The relay on screen, and a menu of your relays. */
@Composable
private fun RelayChip(
    relay: GroupsFeedPage.Relay, relays: List<GroupsFeedPage.Relay>, onPick: (String) -> Unit, onOpenGroups: (String) -> Unit,
) {
    val accent = LocalNostrVaultColors.current.primaryText
    val name = CleanMode.shown(relay.name)
    // The rows as they were when it opened: a message coming in doesn't move them under your finger.
    var menu by remember { mutableStateOf<List<GroupsFeedPage.Relay>?>(null) }
    val open = { menu = relays }
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .heightIn(min = 40.dp)
            .clip(CircleShape)
            .clickable(onClick = open)
            .clearAndSetSemantics {
                contentDescription = "Relay: $name"
                role = Role.Button
                onClick(label = "Choose the relay") { open(); true }
            }
            .padding(start = 10.dp, end = 4.dp),
    ) {
        Text(
            name, color = accent, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f, fill = false).widthIn(max = GroupsFeedBarFit.NAME_DP.dp),
        )
        Icon(NostrVaultIcons.ChevronDown, contentDescription = null, tint = accent, modifier = Modifier.size(16.dp))
    }
    val last = remember { mutableStateOf(relays) }
    menu?.let { last.value = it }
    DockMenuPopup(expanded = menu != null, onDismiss = { menu = null }, closeLabel = "Close the relays", alignEnd = true) {
        last.value.forEach { row ->
            DockHoldMenuRow(
                DockHoldRow(
                    icon = null, label = CleanMode.shown(row.name), current = row.url == relay.url,
                    picture = { GroupPicture(row.icon, 24.dp) },
                ),
                hovered = false,
            ) { menu = null; if (row.url != relay.url) onPick(row.url) }
        }
        DockMenuDivider()
        DockHoldMenuRow(DockHoldRow(NostrVaultIcons.Create, "Join or add a relay", current = false), hovered = false) {
            menu = null
            onOpenGroups(Screen.GroupJoin.createRoute())
        }
    }
}

/** To the chats of the relay on screen, with a dot when one has something new. */
@Composable
private fun ChatsButton(relay: GroupsFeedPage.Relay, hasUnread: Boolean, showsWord: Boolean) {
    val accent = LocalNostrVaultColors.current.primaryText
    val open = { RelayChatsVisit.open(relay.url) }
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp),
        modifier = Modifier
            .heightIn(min = 40.dp)
            .clip(CircleShape)
            .clickable(onClick = open)
            .clearAndSetSemantics {
                contentDescription = "Chats"
                if (hasUnread) stateDescription = "New messages"
                role = Role.Button
                onClick(label = "Open the chats of ${CleanMode.shown(relay.name)}") { open(); true }
            }
            .padding(horizontal = 10.dp),
    ) {
        Box {
            Icon(NostrVaultIcons.Chat, contentDescription = null, tint = accent, modifier = Modifier.size(19.dp))
            if (hasUnread) Box(Modifier.align(Alignment.TopEnd).offset(x = 3.dp, y = (-3).dp).size(8.dp).background(ErrorRed, CircleShape))
        }
        if (showsWord) Text("Chats", color = accent, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
    }
}
