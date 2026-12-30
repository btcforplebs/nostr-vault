package com.nostrvault.ui.screens.relayriver

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ArrowDownward
import androidx.compose.material.icons.filled.ArrowUpward
import androidx.compose.material.icons.filled.Close
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.ui.components.GlobeAccent
import com.nostrvault.ui.components.RingColor
import com.nostrvault.ui.components.glassRectBackground
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.LocalOledMode
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.SuccessGreen

/** What a card can do with its relay, with the button's words. */
internal enum class RiverAction(val title: String) {
    MESSAGES("Open in Messages"), FEED("Relay feed"), EDIT("Edit"), REMOVE("Remove"), ADD("Add"),
}

/** What the card says about a pick. */
internal data class RiverCardWords(
    val icon: ImageVector,
    val title: String,
    val detail: String,
    val tint: Color,
    /** A group relay's groups, listed under its name. */
    val groups: List<RiverMap.GroupRelay.Group> = emptyList(),
    /** Its buttons, in order. A device has none. */
    val actions: List<RiverAction> = emptyList(),
) {
    companion object {
        private val YOURS = listOf(RiverAction.FEED, RiverAction.EDIT, RiverAction.REMOVE)
        private val OTHERS = listOf(RiverAction.FEED, RiverAction.ADD)
        /** No Remove: Messages has none, and a group is never left as a side effect. */
        private val GROUPS = listOf(RiverAction.MESSAGES, RiverAction.FEED)

        /** Null when [pick] has left the river. */
        fun of(pick: RiverPick, map: RiverMap): RiverCardWords? = when (pick) {
            is RiverPick.Source -> map.sources.firstOrNull { it.id == pick.id }
                ?.let { RiverCardWords(Icons.Filled.ArrowDownward, it.name, RiverMap.line(it),
                    if (it.messages && !it.reading) MessageColor else RingColor,
                    actions = if (it.mine) YOURS else OTHERS) }
            is RiverPick.Outlet -> map.outlets.firstOrNull { it.id == pick.id }
                ?.let { RiverCardWords(Icons.Filled.ArrowUpward, it.name, RiverMap.line(it), GlobeAccent, actions = YOURS) }
            is RiverPick.GroupRelay -> map.groupRelays.firstOrNull { it.id == pick.id }
                ?.let { RiverCardWords(NostrVaultIcons.SettingsMediaServers, it.name, RiverMap.line(it), SuccessGreen, it.groups, GROUPS) }
            is RiverPick.Device -> map.devices.firstOrNull { it.id == pick.id }
                ?.let { RiverCardWords(it.icon, it.name, it.status, Color.White) }
            RiverPick.Unit -> null
        }
    }
}

/** What was tapped on the river, in the globe's dark glass. iOS `RiverCard`. */
@Composable
internal fun RiverCard(
    words: RiverCardWords,
    onAction: (RiverAction) -> Unit,
    onGroup: (GroupRef) -> Unit,
    onClose: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Column(
        modifier
            .widthIn(max = 460.dp)
            .fillMaxWidth()
            .glassRectBackground(cornerRadius = 18.dp, isOled = LocalOledMode.current)
            .padding(start = 14.dp, end = 2.dp, top = 8.dp, bottom = 8.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Box(Modifier.size(34.dp).background(words.tint.copy(alpha = 0.16f), CircleShape), contentAlignment = Alignment.Center) {
                Icon(words.icon, contentDescription = null, tint = words.tint, modifier = Modifier.size(18.dp))
            }
            Column(Modifier.weight(1f).semantics(mergeDescendants = true) {}, verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(words.title, color = Color.White, fontSize = 16.sp, fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(words.detail, color = Color.White.copy(alpha = 0.72f), fontSize = 13.sp)
            }
            IconButton(onClick = onClose) {
                Icon(Icons.Filled.Close, contentDescription = "Close", tint = Color.White.copy(alpha = 0.7f), modifier = Modifier.size(18.dp))
            }
        }
        if (words.groups.isNotEmpty()) GroupList(words.groups, onGroup)
        if (words.actions.isNotEmpty()) Actions(words.actions, onAction)
    }
}

/** Lined up with the title; large text puts them on two rows. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Actions(actions: List<RiverAction>, onAction: (RiverAction) -> Unit) {
    FlowRow(
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        modifier = Modifier.fillMaxWidth().padding(start = 46.dp, end = 12.dp),
    ) {
        actions.forEach { action ->
            // 48 to touch, 34 to see.
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier.heightIn(min = 48.dp).clip(CircleShape).clickable(role = Role.Button) { onAction(action) },
            ) {
                Text(
                    action.title, color = if (action == RiverAction.REMOVE) ErrorRed else Color.White,
                    fontSize = 14.sp, fontWeight = FontWeight.SemiBold, maxLines = 1,
                    modifier = Modifier.background(Color.White.copy(alpha = 0.12f), CircleShape).padding(horizontal = 14.dp, vertical = 8.dp),
                )
            }
        }
    }
}

/** Lined up with the title, its people on the right; a tap opens that chat. A long list scrolls, so the river stays in view. */
@Composable
private fun GroupList(groups: List<RiverMap.GroupRelay.Group>, onGroup: (GroupRef) -> Unit) {
    Column(Modifier.heightIn(max = 180.dp).verticalScroll(rememberScrollState()).padding(start = 38.dp, end = 6.dp)) {
        groups.forEach { group ->
            Row(
                horizontalArrangement = Arrangement.spacedBy(12.dp),
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp))
                    .clickable(role = Role.Button, onClickLabel = "Open the chat") { onGroup(group.ref) }
                    .heightIn(min = 44.dp).padding(horizontal = 8.dp),
            ) {
                Text(group.name, color = Color.White, fontSize = 15.sp, fontWeight = FontWeight.Medium, maxLines = 1,
                    overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                group.people?.let { Text(RiverMap.count(it, "person", "people"), color = Color.White.copy(alpha = 0.72f), fontSize = 13.sp, maxLines = 1) }
            }
        }
    }
}
