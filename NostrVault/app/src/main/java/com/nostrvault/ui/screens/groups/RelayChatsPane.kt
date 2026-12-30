package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.groups.GroupWebFold
import com.nostrvault.data.model.groups.RelayPageGroup
import com.nostrvault.service.groups.RelayPageStore
import com.nostrvault.ui.components.GlassScaffold
import com.nostrvault.ui.components.LiveCountPill
import com.nostrvault.ui.navigation.FloatingNavBarInset
import com.nostrvault.ui.navigation.GroupsFeedVisit
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryGroupedBg
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.TertiaryText
import com.nostrvault.util.CleanMode

/**
 * One relay inside Messages: your chats there, newest activity first, then the
 * others it lists. Yours come from what the app already holds, so they show at
 * once; the others are asked for while this is open, without signing in.
 * Apple twin: Views/Groups/RelayChatsView.swift (Tory).
 */
@Composable
internal fun RelayChatsPane(
    relayUrl: String,
    onGroupClick: (GroupRef) -> Unit,
    /** A group's own page: its picture, and a chat you aren't in yet (Join is there). */
    onGroupPage: (GroupRef) -> Unit,
    onAbout: () -> Unit,
    onBack: () -> Unit,
    modifier: Modifier = Modifier,
    groups: GroupsViewModel = hiltViewModel(),
    more: RelayChatsViewModel = hiltViewModel(),
    webFold: GroupWebFoldViewModel = hiltViewModel(),
) {
    DisposableEffect(relayUrl) {
        more.opened(relayUrl)
        onDispose { more.closed(relayUrl) }
    }
    val relays by groups.relays.relays.collectAsState()
    val pages by groups.groups.relayPages.entries.collectAsState()
    val states by groups.states.collectAsState()
    val relayStates by groups.relayStates.collectAsState()
    val profiles by groups.profiles.collectAsState()
    val muteSettings by groups.muteSettings.collectAsState()
    val trusted by webFold.trusted.collectAsState()
    val blocked by webFold.blocked.collectAsState()
    val own by webFold.own.collectAsState()
    val listed by remember(relayUrl) { more.reader(relayUrl) }.state.collectAsState()

    val relay = remember(relays, relayUrl) { relays.firstOrNull { it.url == relayUrl } }
    val chats = relay?.chats.orEmpty()
    val entries = remember(chats) { chats.map { it.entry } }
    val byRef = remember(chats) { chats.associateBy { it.ref } }
    val others = remember(listed.groups, byRef) { listed.groups.filter { it.ref !in byRef } }
    val info = pages[relayUrl]?.info
    val name = RelayPageStore.name(relayUrl, info)
    val moves = RelayChatsMoves(onAllChats = {}, onChat = onGroupClick, onFeed = { GroupsFeedVisit.open(relayUrl) }, onAbout = onAbout)
    val list = rememberLazyListState()
    StayAtTop(list, chats.firstOrNull()?.ref)

    GlassScaffold(
        modifier = modifier.testTag("relay-chats"),
        toolbar = { RelayChatsToolbar(name, info?.iconUrl, chats, moves, onBack) },
    ) { padding ->
        LazyColumn(
            state = list,
            // Clear of the floating tab bar.
            contentPadding = PaddingValues(bottom = FloatingNavBarInset.height.value + 16.dp),
            modifier = Modifier.fillMaxSize().padding(padding),
        ) {
            groupInboxSection(
                entries = entries,
                states = states,
                relayStates = relayStates,
                profiles = profiles,
                memberName = groups::memberName,
                onFetchProfiles = groups::fetchProfiles,
                onGroupClick = onGroupClick,
                onGroupPicture = onGroupPage,
                chats = byRef,
                muteSettings = muteSettings,
                onSetMute = groups.mute::set,
                foldOf = { GroupWebFold.fold(it, trusted, blocked, own, emptySet()) },
            )
            if (others.isNotEmpty()) {
                item(key = "more") { MessagesHeading(if (chats.isEmpty()) "Chats here" else "More chats here", Modifier.padding(top = 8.dp)) }
                items(others, key = { "more:" + it.ref.groupId }) { MoreChatRow(it) { onGroupPage(it.ref) } }
            } else item(key = "status") {
                when {
                    !listed.listed -> Box(Modifier.fillMaxWidth().padding(24.dp), contentAlignment = Alignment.Center) {
                        CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                    }
                    // With chats of yours above, their own rows say what is wrong.
                    chats.isNotEmpty() -> Unit
                    else -> Text(
                        if (listed.unreachable) "Couldn't reach this relay." else "This relay doesn't list any groups.",
                        color = SecondaryText, fontSize = 14.sp, modifier = Modifier.fillMaxWidth().padding(24.dp),
                    )
                }
            }
        }
    }
}

/** A chat you aren't in: a tap opens its page, where Join is. */
@Composable
private fun MoreChatRow(group: RelayPageGroup, onClick: () -> Unit) {
    val colors = LocalNostrVaultColors.current
    val line = remember(group.info.about, group.members) {
        val members = when (val n = group.members) { null -> null; 1 -> "1 member"; else -> "$n members" }
        val about = group.info.about.lineSequence().map { it.trim() }.filter { it.isNotEmpty() }.joinToString(" ").take(120).ifEmpty { null }
        listOfNotNull(members, about).joinToString(" · ")
    }
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.fillMaxWidth().background(SecondaryGroupedBg)
            .clickable(role = Role.Button, onClickLabel = "Open group page", onClick = onClick).padding(horizontal = 16.dp, vertical = 14.dp),
    ) {
        GroupPicture(group.info.pictureUrl, 52.dp)
        Column(Modifier.weight(1f).padding(horizontal = 14.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    CleanMode.shown(group.info.name), color = PrimaryText, fontSize = 15.sp, fontWeight = FontWeight.SemiBold,
                    maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false),
                )
                LiveCountPill(group.voice?.size ?: 0, Modifier.padding(start = 6.dp))
            }
            if (line.isNotEmpty()) Text(
                CleanMode.shown(line), color = SecondaryText, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 4.dp),
            )
        }
        if (group.info.isClosed) {
            Text("Invite only", color = SecondaryText, fontSize = 13.sp, maxLines = 1)
            Icon(NostrVaultIcons.Navigate, null, tint = TertiaryText, modifier = Modifier.padding(start = 4.dp).size(18.dp))
        } else Text(
            "Join", color = colors.primaryText, fontSize = 14.sp, fontWeight = FontWeight.SemiBold,
            modifier = Modifier.background(colors.primary.copy(alpha = 0.14f), CircleShape).padding(horizontal = 14.dp, vertical = 7.dp),
        )
    }
}
