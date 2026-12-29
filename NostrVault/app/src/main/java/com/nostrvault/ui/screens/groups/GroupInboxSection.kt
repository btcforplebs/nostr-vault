package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.background
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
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
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.MessageLine
import com.nostrvault.data.model.groups.GroupList10009
import com.nostrvault.data.model.groups.GroupMessage
import com.nostrvault.data.model.groups.GroupWebFold
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.remote.WebSocketClient
import com.nostrvault.service.groups.GroupMuteSetting
import com.nostrvault.service.groups.GroupService
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryGroupedBg
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.TertiaryText
import com.nostrvault.ui.theme.WarningYellow
import com.nostrvault.util.CleanMode
import com.nostrvault.util.RelativeTime

/**
 * The rows of the Messages Groups tab (groups rebuild D3; tabs, Logen 0ae266b3).
 * One row per group in the account's kind 10009 or joined here.
 * Apple twin: Views/Groups/GroupInboxSection.swift.
 */
internal fun LazyListScope.groupInboxSection(
    entries: List<GroupList10009.Entry>,
    states: Map<GroupRef, GroupService.GroupState>,
    relayStates: Map<String, WebSocketClient.ConnectionState>,
    profiles: Map<String, FeedProfile>,
    memberName: (String, Map<String, FeedProfile>) -> String,
    onFetchProfiles: (List<String>) -> Unit,
    onGroupClick: (GroupRef) -> Unit,
    /** A tap on a group's picture: its page. The rest of the row opens the chat. */
    onGroupPicture: (GroupRef) -> Unit,
    /** Groups with a message newer than what was read here (MessagesTabUnread). */
    unread: Set<GroupRef> = emptySet(),
    /** Groups muted right now (GroupMute): a grey dot and a bell-slash. */
    muted: Set<GroupRef> = emptySet(),
    /** Each group's stored notification setting, for the long-press menu's check. */
    muteSettings: Map<GroupRef, GroupMuteSetting> = emptyMap(),
    /** A pick from a row's long-press menu. */
    onSetMute: (GroupRef, GroupMuteSetting) -> Unit = { _, _ -> },
    /** How each last message folds (GroupWebFold, nothing revealed): a folded one shows its label, never its words. */
    foldOf: (GroupMessage) -> GroupWebFold.Fold = { GroupWebFold.Fold.OUTSIDE },
    /** What a search found in each group (GroupSearch), shown in place of its last message. */
    hits: Map<GroupRef, GroupSearch.Hit> = emptyMap(),
) {
    items(items = entries, key = { "group:" + it.ref.canonicalId + "|" + it.ref.relayUrl }) { entry ->
        GroupRow(
            entry = entry,
            state = states[entry.ref],
            problem = GroupsViewModel.problem(entry.ref, states, relayStates),
            profiles = profiles,
            memberName = memberName,
            onFetchProfiles = onFetchProfiles,
            hasUnread = entry.ref in unread,
            isMuted = entry.ref in muted,
            muteSetting = muteSettings[entry.ref],
            onSetMute = { onSetMute(entry.ref, it) },
            foldOf = foldOf,
            hit = hits[entry.ref],
            onClick = { onGroupClick(entry.ref) },
            onPicture = { onGroupPicture(entry.ref) },
        )
    }
}

/** The Groups tab's first row: join a group by its link (moved here from the header). */
internal fun LazyListScope.joinGroupRow(onJoinGroup: () -> Unit) {
    item(key = "join-group") {
        val accent = LocalNostrVaultColors.current.primary
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier
                .fillMaxWidth()
                .background(SecondaryGroupedBg)
                .clickable(onClick = onJoinGroup)
                .padding(horizontal = 16.dp, vertical = 14.dp),
        ) {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier.size(52.dp).clip(CircleShape).background(accent.copy(alpha = 0.12f)),
            ) { Icon(NostrVaultIcons.Groups, contentDescription = null, tint = accent, modifier = Modifier.size(24.dp)) }
            Spacer(Modifier.width(14.dp))
            Text("Join a group", color = accent, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
            Icon(NostrVaultIcons.Navigate, contentDescription = null, tint = TertiaryText, modifier = Modifier.size(18.dp))
        }
    }
}

/** Under the Join row: make a new group (GroupCreateScreen). */
internal fun LazyListScope.createGroupRow(onCreateGroup: () -> Unit) {
    item(key = "create-group") {
        val accent = LocalNostrVaultColors.current.primary
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier
                .fillMaxWidth()
                .background(SecondaryGroupedBg)
                .clickable(onClick = onCreateGroup)
                .padding(horizontal = 16.dp, vertical = 14.dp),
        ) {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier.size(52.dp).clip(CircleShape).background(accent.copy(alpha = 0.12f)),
            ) { Icon(NostrVaultIcons.Create, contentDescription = null, tint = accent, modifier = Modifier.size(24.dp)) }
            Spacer(Modifier.width(14.dp))
            Text("Create a group", color = accent, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
            Icon(NostrVaultIcons.Navigate, contentDescription = null, tint = TertiaryText, modifier = Modifier.size(18.dp))
        }
    }
}

/** Under the Join row when there are no groups, or none match a search. */
internal fun LazyListScope.groupsEmptyRow(text: String) {
    item(key = "groups-empty") {
        Text(text, color = SecondaryText, fontSize = 14.sp, modifier = Modifier.fillMaxWidth().padding(24.dp))
    }
}

/** One group: its picture, name, and the last message, or why there is none. Long-press: notifications. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun GroupRow(
    entry: GroupList10009.Entry,
    state: GroupService.GroupState?,
    problem: String?,
    profiles: Map<String, FeedProfile>,
    memberName: (String, Map<String, FeedProfile>) -> String,
    onFetchProfiles: (List<String>) -> Unit,
    hasUnread: Boolean,
    isMuted: Boolean,
    muteSetting: GroupMuteSetting?,
    onSetMute: (GroupMuteSetting) -> Unit,
    foldOf: (GroupMessage) -> GroupWebFold.Fold,
    hit: GroupSearch.Hit?,
    onClick: () -> Unit,
    onPicture: () -> Unit,
) {
    // A muted group's dot is grey: something new, but it won't call for you.
    val accent = if (isMuted) TertiaryText else LocalNostrVaultColors.current.primary
    val last = hit?.message ?: state?.messages?.lastOrNull()
    // A search asks no relay for anything, not even a name.
    if (last != null && hit == null) LaunchedEffect(last.senderPubkey) { onFetchProfiles(listOf(last.senderPubkey)) }
    var menu by remember { mutableStateOf(false) }
    Box {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier
                .fillMaxWidth()
                .background(SecondaryGroupedBg)
                .combinedClickable(onClick = onClick, onLongClick = { menu = true }, onLongClickLabel = "Notifications")
                .padding(horizontal = 16.dp, vertical = 18.dp),
        ) {
            Box {
                Box(
                    Modifier.clip(CircleShape)
                        .combinedClickable(
                            role = Role.Button, onClickLabel = "Open group page",
                            onLongClickLabel = "Notifications", onLongClick = { menu = true }, onClick = onPicture,
                        )
                        .semantics { contentDescription = "Group page" },
                ) { GroupPicture(state?.info?.pictureUrl, 52.dp) }
                // The same dot the Direct rows punch into the avatar.
                if (hasUnread) {
                    Box(
                        Modifier
                            .align(Alignment.TopEnd)
                            .size(14.dp)
                            .background(SecondaryGroupedBg, CircleShape)
                            .padding(2.dp)
                            .background(accent, CircleShape),
                    )
                }
            }
            Spacer(Modifier.width(14.dp))
            Column(Modifier.weight(1f)) {
                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                    // Name and bell-slash share the room left of the time; the bell sits right after the name.
                    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.weight(1f)) {
                        Text(
                            GroupsViewModel.displayName(entry, state),
                            color = PrimaryText,
                            fontSize = 15.sp,
                            fontWeight = if (hasUnread) FontWeight.Bold else FontWeight.SemiBold,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f, fill = false),
                        )
                        if (isMuted) {
                            Spacer(Modifier.width(4.dp))
                            Icon(NostrVaultIcons.NotificationsMuted, contentDescription = "Muted", tint = TertiaryText, modifier = Modifier.size(14.dp))
                        }
                    }
                    // Someone is in its voice room (relay-signed 39004): "Live · N" before the time.
                    val liveCount = com.nostrvault.service.groups.GroupLive.count(state)
                    if (liveCount > 0) {
                        Spacer(Modifier.width(6.dp))
                        com.nostrvault.ui.components.LiveCountPill(liveCount)
                    }
                    if (last != null) {
                        Spacer(Modifier.width(6.dp))
                        Text(RelativeTime.abbreviated(last.createdAt, System.currentTimeMillis() / 1000), color = SecondaryText, fontSize = 12.sp)
                    }
                }
                Spacer(Modifier.height(5.dp))
                when {
                    last != null && hit?.excerpt != null -> Text(
                        "${memberName(last.senderPubkey, profiles)}: ${CleanMode.shown(hit.excerpt)}",
                        color = SecondaryText, fontSize = 13.sp, maxLines = 2, overflow = TextOverflow.Ellipsis,
                    )
                    problem != null -> Row(verticalAlignment = Alignment.CenterVertically) {
                        Icon(NostrVaultIcons.Alert, null, tint = WarningYellow, modifier = Modifier.size(14.dp))
                        Spacer(Modifier.width(4.dp))
                        Text(problem, color = SecondaryText, fontSize = 13.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    }
                    last != null -> Text(
                        "${memberName(last.senderPubkey, profiles)}: ${lastLine(last, foldOf(last), profiles)}",
                        color = SecondaryText, fontSize = 13.sp, maxLines = 2, overflow = TextOverflow.Ellipsis,
                    )
                    state?.loaded == true -> Text("No messages yet", color = SecondaryText, fontSize = 13.sp)
                    else -> Text("Loading…", color = SecondaryText, fontSize = 13.sp)
                }
            }
            Spacer(Modifier.width(8.dp))
            Icon(NostrVaultIcons.Navigate, contentDescription = null, tint = TertiaryText, modifier = Modifier.size(18.dp))
        }
        GroupMuteMenu(expanded = menu, current = muteSetting, onPick = onSetMute, onDismiss = { menu = false })
    }
}

/** The inbox row's last line: the words, or the fold label for someone outside your web (Tron #3280). */
private fun lastLine(m: GroupMessage, fold: GroupWebFold.Fold, profiles: Map<String, FeedProfile>): String {
    if (fold == GroupWebFold.Fold.SHOWN) return MessageLine.of(m.content, profiles, GroupChatMedia.typed(m.media))
    val parts = GroupChatMedia.parts(m.content, m.media)
    return GroupWebFold.outsideLine(fold, m.content, parts.text.isNotEmpty(), parts.images.size, parts.videos.size)
}

/** A group's picture (39000 `picture`, https only), or a neutral people mark. */
@Composable
internal fun GroupPicture(url: String?, size: Dp, mark: ImageVector = NostrVaultIcons.Groups) {
    val accent = LocalNostrVaultColors.current.primary
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier.size(size).clip(CircleShape).background(accent.copy(alpha = 0.12f)),
    ) {
        // The mark goes once the picture is in, so it never shows through a see-through one; a failed load leaves it.
        var loaded by remember(url) { mutableStateOf(false) }
        if (!loaded) Icon(mark, contentDescription = null, tint = accent, modifier = Modifier.size(size * 0.45f))
        if (url != null) {
            coil.compose.AsyncImage(
                model = url,
                contentDescription = null,
                contentScale = androidx.compose.ui.layout.ContentScale.Crop,
                onSuccess = { loaded = true },
                modifier = Modifier.size(size).clip(CircleShape),
            )
        }
    }
}
