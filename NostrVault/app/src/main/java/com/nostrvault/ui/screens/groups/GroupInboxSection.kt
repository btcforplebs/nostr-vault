package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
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
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.groups.GroupList10009
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.remote.WebSocketClient
import com.nostrvault.service.groups.GroupService
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryGroupedBg
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.TertiaryText
import com.nostrvault.ui.theme.WarningYellow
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
    /** Groups with a message newer than what was read here (MessagesTabUnread). */
    unread: Set<GroupRef> = emptySet(),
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
            onClick = { onGroupClick(entry.ref) },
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

/** One group: its picture, name, and the last message, or why there is none. */
@Composable
private fun GroupRow(
    entry: GroupList10009.Entry,
    state: GroupService.GroupState?,
    problem: String?,
    profiles: Map<String, FeedProfile>,
    memberName: (String, Map<String, FeedProfile>) -> String,
    onFetchProfiles: (List<String>) -> Unit,
    hasUnread: Boolean,
    onClick: () -> Unit,
) {
    val accent = LocalNostrVaultColors.current.primary
    val last = state?.messages?.lastOrNull()
    if (last != null) LaunchedEffect(last.senderPubkey) { onFetchProfiles(listOf(last.senderPubkey)) }
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .background(SecondaryGroupedBg)
            .clickable(onClick = onClick)
            .padding(horizontal = 16.dp, vertical = 18.dp),
    ) {
        Box {
            GroupPicture(state?.info?.pictureUrl, 52.dp)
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
                Text(
                    GroupsViewModel.displayName(entry, state),
                    color = PrimaryText,
                    fontSize = 15.sp,
                    fontWeight = if (hasUnread) FontWeight.Bold else FontWeight.SemiBold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                if (last != null) {
                    Spacer(Modifier.width(6.dp))
                    Text(RelativeTime.abbreviated(last.createdAt, System.currentTimeMillis() / 1000), color = SecondaryText, fontSize = 12.sp)
                }
            }
            Spacer(Modifier.height(5.dp))
            when {
                problem != null -> Row(verticalAlignment = Alignment.CenterVertically) {
                    Icon(NostrVaultIcons.Alert, null, tint = WarningYellow, modifier = Modifier.size(14.dp))
                    Spacer(Modifier.width(4.dp))
                    Text(problem, color = SecondaryText, fontSize = 13.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
                }
                last != null -> Text(
                    "${memberName(last.senderPubkey, profiles)}: ${last.content}",
                    color = SecondaryText, fontSize = 13.sp, maxLines = 2, overflow = TextOverflow.Ellipsis,
                )
                state?.loaded == true -> Text("No messages yet", color = SecondaryText, fontSize = 13.sp)
                else -> Text("Loading…", color = SecondaryText, fontSize = 13.sp)
            }
        }
        Spacer(Modifier.width(8.dp))
        Icon(NostrVaultIcons.Navigate, contentDescription = null, tint = TertiaryText, modifier = Modifier.size(18.dp))
    }
}

/** A group's picture (39000 `picture`, https only), or a neutral people mark. */
@Composable
internal fun GroupPicture(url: String?, size: Dp) {
    val accent = LocalNostrVaultColors.current.primary
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier.size(size).clip(CircleShape).background(accent.copy(alpha = 0.12f)),
    ) {
        Icon(NostrVaultIcons.Groups, contentDescription = null, tint = accent, modifier = Modifier.size(size * 0.45f))
        // Drawn over the mark once it loads; a failed load leaves the mark.
        if (url != null) {
            coil.compose.AsyncImage(
                model = url,
                contentDescription = null,
                contentScale = androidx.compose.ui.layout.ContentScale.Crop,
                modifier = Modifier.size(size).clip(CircleShape),
            )
        }
    }
}
