package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.service.groups.RelayChats
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.OnAccent
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.WindowBackground
import com.nostrvault.ui.theme.motionItem
import com.nostrvault.util.CleanMode

/** Up to this many relays, Join is a circle at the end of the row; past it, a button beside the heading that never scrolls away. */
private const val JOIN_IN_ROW = 3

/** A heading in Messages: Groups, People, More chats here. */
@Composable
internal fun MessagesHeading(text: String, modifier: Modifier = Modifier, action: @Composable () -> Unit = {}) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = modifier.fillMaxWidth().heightIn(min = 44.dp).padding(start = 20.dp, end = 8.dp),
    ) {
        Text(text, color = PrimaryText, fontSize = 17.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f).semantics { heading() })
        action()
    }
}

/**
 * Your group relays on top of Messages, newest activity first: picture, name,
 * what's unread, and a ring when people are in voice. A tap opens the relay's
 * chats. Drawn from [RelayChats] as it is: nothing is sorted or asked for here.
 * Apple twin: Views/Groups/GroupRelaysRow.swift (Tory).
 */
@Composable
internal fun GroupRelaysRow(relays: List<RelayChats>, onRelay: (String) -> Unit, onJoin: () -> Unit, modifier: Modifier = Modifier) {
    val list = rememberLazyListState()
    val joinInRow = relays.size <= JOIN_IN_ROW
    StayAtTop(list, relays.firstOrNull()?.url)
    Column(modifier.fillMaxWidth()) {
        MessagesHeading("Groups") { if (!joinInRow) JoinButton(onJoin) }
        LazyRow(state = list, contentPadding = PaddingValues(horizontal = 8.dp), modifier = Modifier.fillMaxWidth()) {
            items(relays, key = { it.url }) { relay -> RelayCircle(relay, motionItem()) { onRelay(relay.url) } }
            if (joinInRow) item(key = "join") { JoinCircle(motionItem(), onJoin) }
        }
    }
}

/**
 * A lazy list keeps the row it had on top in place when another moves above
 * it. At the very top the new first row should show instead.
 */
@Composable
internal fun StayAtTop(list: LazyListState, first: Any?) {
    val last = remember { arrayOf(first) }
    SideEffect {
        if (last[0] == first) return@SideEffect
        last[0] = first
        if (list.firstVisibleItemIndex == 0 && list.firstVisibleItemScrollOffset == 0) list.requestScrollToItem(0)
    }
}

/** What TalkBack says for a relay: "Trailhead, 6 chats, 7 new, 2 in voice". */
internal fun relayLabel(relay: RelayChats, name: String): String = listOfNotNull(
    name,
    if (relay.chats.size == 1) "1 chat" else "${relay.chats.size} chats",
    "${relay.newCount} new".takeIf { relay.newCount > 0 },
    "${relay.live} in voice".takeIf { relay.live > 0 },
).joinToString(", ")

@Composable
private fun RelayCircle(relay: RelayChats, modifier: Modifier, onClick: () -> Unit) {
    val name = CleanMode.shown(relay.name)
    val label = relayLabel(relay, name)
    CircleItem(name, label, "Open its chats", modifier, onClick) {
        Box(
            Modifier.size(70.dp).then(if (relay.live > 0) Modifier.border(2.5.dp, ErrorRed, CircleShape) else Modifier),
            contentAlignment = Alignment.Center,
        ) { GroupPicture(relay.iconUrl, 60.dp, NostrVaultIcons.SettingsMediaServers) }
        if (relay.newCount > 0) CountPill(relay.newCount, Modifier.align(Alignment.TopEnd).offset(x = 3.dp).background(WindowBackground, CircleShape).padding(2.dp))
        if (relay.live > 0) Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(2.dp),
            modifier = Modifier.align(Alignment.BottomCenter).offset(y = 5.dp)
                .background(WindowBackground, CircleShape).padding(2.dp)
                .background(ErrorRed, CircleShape).padding(horizontal = 6.dp, vertical = 1.dp),
        ) {
            Icon(NostrVaultIcons.Waveform, null, tint = OnAccent, modifier = Modifier.size(10.dp))
            Text(RelayChats.countText(relay.live), color = OnAccent, fontSize = 11.sp, fontWeight = FontWeight.Bold)
        }
    }
}

/** An unread count; grey for a muted chat. */
@Composable
internal fun CountPill(count: Int, modifier: Modifier = Modifier, color: androidx.compose.ui.graphics.Color = LocalNostrVaultColors.current.primary) {
    Text(
        RelayChats.countText(count), color = OnAccent, fontSize = 11.sp, fontWeight = FontWeight.Bold, textAlign = TextAlign.Center, maxLines = 1,
        modifier = modifier.semantics { contentDescription = "$count new" }.background(color, CircleShape).defaultMinSize(minWidth = 20.dp).padding(horizontal = 6.dp, vertical = 2.dp),
    )
}

@Composable
private fun JoinCircle(modifier: Modifier, onJoin: () -> Unit) {
    val colors = LocalNostrVaultColors.current
    CircleItem("Join", "Join or create a group", null, modifier, onJoin, accent = true) {
        Box(Modifier.size(70.dp), contentAlignment = Alignment.Center) {
            Box(Modifier.size(60.dp).background(colors.primary.copy(alpha = 0.12f), CircleShape), contentAlignment = Alignment.Center) {
                Icon(NostrVaultIcons.Create, null, tint = colors.primary, modifier = Modifier.size(26.dp))
            }
        }
    }
}

@Composable
private fun CircleItem(
    name: String,
    label: String,
    clickLabel: String?,
    modifier: Modifier,
    onClick: () -> Unit,
    accent: Boolean = false,
    circle: @Composable androidx.compose.foundation.layout.BoxScope.() -> Unit,
) {
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        modifier = modifier.width(84.dp)
            .clip(androidx.compose.foundation.shape.RoundedCornerShape(16.dp))
            .clickable(role = Role.Button, onClickLabel = clickLabel, onClick = onClick)
            .semantics(mergeDescendants = true) { contentDescription = label }
            .padding(vertical = 4.dp),
    ) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.clearAndSetSemantics {}) {
            Box(content = circle)
            Text(
                name, color = if (accent) LocalNostrVaultColors.current.primaryText else PrimaryText, fontSize = 12.sp, fontWeight = FontWeight.Medium,
                textAlign = TextAlign.Center, maxLines = 1, overflow = TextOverflow.Ellipsis,
                modifier = Modifier.fillMaxWidth().padding(start = 4.dp, end = 4.dp, top = 8.dp),
            )
        }
    }
}

@Composable
private fun JoinButton(onJoin: () -> Unit) {
    val accent = LocalNostrVaultColors.current.primaryText
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
        modifier = Modifier.clip(CircleShape).clickable(role = Role.Button, onClick = onJoin)
            .semantics(mergeDescendants = true) { contentDescription = "Join or create a group" }
            .heightIn(min = 44.dp).padding(horizontal = 12.dp),
    ) {
        Icon(NostrVaultIcons.Create, null, tint = accent, modifier = Modifier.size(18.dp))
        Text("Join", color = accent, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.clearAndSetSemantics {})
    }
}
