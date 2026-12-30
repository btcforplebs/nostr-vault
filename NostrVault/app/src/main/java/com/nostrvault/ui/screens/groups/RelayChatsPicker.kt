package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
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
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.service.groups.RelayChat
import com.nostrvault.service.groups.RelayPageStore
import com.nostrvault.ui.components.GlassPill
import com.nostrvault.ui.navigation.DockHoldMenuRow
import com.nostrvault.ui.navigation.DockHoldRow
import com.nostrvault.ui.navigation.DockMenuDivider
import com.nostrvault.ui.navigation.DockMenuPopup
import com.nostrvault.ui.navigation.GroupsFeedVisit
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.util.CleanMode

/** What a relay's picker leads to, from its chats and from one of them. */
internal class RelayChatsMoves(
    /** The relay's list of chats. */
    val onAllChats: () -> Unit,
    val onChat: (GroupRef) -> Unit,
    /** The relay in Feed ([GroupsFeedVisit]). */
    val onFeed: () -> Unit,
    /** The relay's own page. */
    val onAbout: () -> Unit,
)

/**
 * The top left of a relay's chats, and of each chat: the relay's picture and
 * name over what is open, and a menu to hop to another of its chats.
 * Apple twin: Views/Groups/RelayChatsPicker.swift (Tory).
 */
@Composable
internal fun RelayChatsPicker(
    relayName: String,
    iconUrl: String?,
    chats: List<RelayChat>,
    /** The chat on screen, or null for the relay's list. */
    open: GroupRef?,
    title: String,
    moves: RelayChatsMoves,
    modifier: Modifier = Modifier,
) {
    var expanded by remember { mutableStateOf(false) }
    val relay = CleanMode.shown(relayName)
    val shown = CleanMode.shown(title)
    Box(modifier) {
        GlassPill(
            horizontalArrangement = Arrangement.Start,
            modifier = Modifier.clip(CircleShape)
                .clickable(role = Role.Button, onClickLabel = "Switch chat") { expanded = true }
                .semantics(mergeDescendants = true) { contentDescription = "$relay: $shown" },
        ) {
            GroupPicture(iconUrl, 32.dp, NostrVaultIcons.SettingsMediaServers)
            Column(Modifier.weight(1f, fill = false).padding(start = 8.dp)) {
                Text(relay, color = SecondaryText, style = LocalTextStyle.current.merge(RelayNameLook), maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(shown, color = PrimaryText, fontSize = 15.sp, lineHeight = 18.sp, fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            Icon(NostrVaultIcons.ChevronDown, null, tint = PrimaryText, modifier = Modifier.padding(start = 2.dp, end = 4.dp).size(16.dp))
        }
        // The popup scrolls when a relay has more chats than fit under the pill.
        DockMenuPopup(expanded = expanded, onDismiss = { expanded = false }, closeLabel = "Close chats") {
            fun go(move: () -> Unit): () -> Unit = { expanded = false; move() }
            PickerRow(DockHoldRow(NostrVaultIcons.Messages, "All chats", current = open == null), go(moves.onAllChats))
            DockMenuDivider()
            chats.forEach { chat ->
                PickerRow(
                    DockHoldRow(
                        null, CleanMode.shown(chat.name), current = chat.ref == open, hasNews = chat.newCount > 0 && !chat.muted && chat.ref != open,
                        newsLabel = "Unread", muted = chat.muted,
                        picture = {
                            if (chat.muted) Icon(NostrVaultIcons.NotificationsMuted, null, tint = SecondaryText, modifier = Modifier.size(19.dp))
                            else GroupPicture(chat.pictureUrl, 24.dp)
                        },
                    ),
                    if (chat.ref == open) go {} else go { moves.onChat(chat.ref) },
                )
            }
            if (chats.isNotEmpty()) DockMenuDivider()
            if (GroupsFeedVisit.ready) PickerRow(DockHoldRow(NostrVaultIcons.TabFeed, "$relay in Feed", current = false), go(moves.onFeed))
            PickerRow(DockHoldRow(NostrVaultIcons.Info, "About $relay", current = false), go(moves.onAbout))
        }
    }
}

@Composable
private fun PickerRow(spec: DockHoldRow, onClick: () -> Unit) = DockHoldMenuRow(spec = spec, hovered = false, onClick = onClick)

/** How the bar over a relay's chats fits: a tablet's list column is narrower than most phones. */
internal object RelayChatsBarFit {
    /** All of the bar but the relay's name and the word Feed: Back, the gaps, the pictures and About. */
    const val REST_DP = 272f
    /** Feed keeps its word while the relay's whole name still fits beside it. */
    fun showsFeedWord(barDp: Float, nameDp: Float, wordDp: Float): Boolean = barDp - REST_DP - wordDp >= nameDp
}

/**
 * The bar over a relay's chats: Back, the picker, then Feed (once there is one) and About.
 * When the relay's name is too long for that, Feed drops its word first (as Chats does in GroupsFeedBar).
 */
@Composable
internal fun RelayChatsToolbar(
    relayName: String,
    iconUrl: String?,
    chats: List<RelayChat>,
    moves: RelayChatsMoves,
    onBack: () -> Unit,
) {
    val accent = LocalNostrVaultColors.current.primary
    val measurer = rememberTextMeasurer()
    val density = LocalDensity.current
    val style = LocalTextStyle.current
    val shown = CleanMode.shown(relayName)
    val (nameDp, wordDp) = remember(shown, density, style, measurer) {
        fun width(text: String, look: TextStyle) =
            with(density) { measurer.measure(text, style.merge(look), maxLines = 1).size.width.toDp().value }
        width(shown, RelayNameLook) to width("Feed", FeedWordLook)
    }
    BoxWithConstraints(Modifier.fillMaxWidth().statusBarsPadding()) {
        val feedWord = RelayChatsBarFit.showsFeedWord(maxWidth.value, nameDp, wordDp)
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 8.dp),
        ) {
            GlassPill {
                IconButton(onClick = onBack, modifier = Modifier.size(40.dp)) {
                    Icon(NostrVaultIcons.Back, "Back to Messages", tint = PrimaryText, modifier = Modifier.size(22.dp))
                }
            }
            Spacer(Modifier.width(8.dp))
            // Takes what the buttons leave, so a long name is cut and never pushes them off a small phone.
            Row(Modifier.weight(1f)) {
                RelayChatsPicker(relayName, iconUrl, chats, open = null, title = "Chats", moves = moves)
            }
            Spacer(Modifier.width(8.dp))
            GlassPill {
                if (GroupsFeedVisit.ready) {
                    if (feedWord) TextButton(onClick = moves.onFeed) {
                        Icon(NostrVaultIcons.TabFeed, null, tint = accent, modifier = Modifier.size(20.dp))
                        Text("Feed", color = accent, style = style.merge(FeedWordLook), modifier = Modifier.padding(start = 6.dp))
                    } else IconButton(onClick = moves.onFeed, modifier = Modifier.size(40.dp)) {
                        Icon(NostrVaultIcons.TabFeed, "Feed", tint = accent, modifier = Modifier.size(24.dp))
                    }
                }
                IconButton(onClick = moves.onAbout, modifier = Modifier.size(40.dp)) {
                    Icon(NostrVaultIcons.Info, "About $shown", tint = accent, modifier = Modifier.size(24.dp))
                }
            }
        }
    }
}

private val RelayNameLook = TextStyle(fontSize = 11.sp, lineHeight = 13.sp)
private val FeedWordLook = TextStyle(fontSize = 15.sp, fontWeight = FontWeight.SemiBold)

/** A chat's title: the same picker, naming the chat. */
@Composable
internal fun GroupChatTitle(ref: GroupRef, title: String, moves: RelayChatsMoves, viewModel: GroupsViewModel) {
    val relays by viewModel.relays.relays.collectAsState()
    val pages by viewModel.groups.relayPages.entries.collectAsState()
    val info = pages[ref.relayUrl]?.info
    RelayChatsPicker(
        relayName = RelayPageStore.name(ref.relayUrl, info),
        iconUrl = info?.iconUrl,
        chats = remember(relays, ref) { relays.firstOrNull { it.url == ref.relayUrl }?.chats.orEmpty() },
        open = ref,
        title = title,
        moves = moves,
    )
}
