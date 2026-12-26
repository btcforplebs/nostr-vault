package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.MessageLine
import com.nostrvault.data.model.groups.GroupMessage
import com.nostrvault.data.model.groups.GroupPage
import com.nostrvault.service.groups.GroupService
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.SeparatorColor
import com.nostrvault.util.CleanMode
import com.nostrvault.util.RelativeTime

/**
 * "Recent activity" on a group's page: the newest messages, and one Reveal row
 * for newer ones from outside your web. A tap opens the chat; in a group you
 * haven't joined the rows are only to read.
 * Apple twin: Views/Groups/GroupPageActivitySection.swift.
 */
@Composable
internal fun GroupPageActivitySection(
    content: GroupPageContent?,
    state: GroupService.GroupState?,
    isMember: Boolean,
    profiles: Map<String, FeedProfile>,
    web: GroupPageWeb,
    viewModel: GroupsViewModel,
    onOpenChat: () -> Unit,
    onReveal: (List<GroupMessage>) -> Unit,
) {
    val activity = content?.activity ?: GroupPage.Activity()
    GroupPageSection("Recent activity", more = "Open chat".takeIf { isMember }, onMore = onOpenChat) {
        GroupPageCard {
            activity.rows.forEachIndexed { i, m ->
                if (i > 0) GroupPageDivider()
                ActivityRow(m, content?.photos?.get(m.id), profiles, web, viewModel, onOpenChat.takeIf { isMember })
            }
            if (activity.held.isNotEmpty()) {
                if (activity.rows.isNotEmpty()) HorizontalDivider(color = SeparatorColor)
                HeldRow(content!!.heldLabel) { onReveal(activity.held.take(GroupPage.ACTIVITY_ROWS)) }
            }
            if (activity.rows.isEmpty() && activity.held.isEmpty()) GroupPageEmpty(
                when {
                    content == null -> null
                    state?.loaded == true && state.messages.isEmpty() -> "No messages yet"
                    // Only blocked people have written, or the newest are still being read.
                    state?.loaded == true -> "Nothing to show"
                    state?.problem != null -> if (isMember) "The chat didn't load." else "Join to see the chat."
                    else -> null
                },
            )
        }
    }
}

@Composable
private fun ActivityRow(
    m: GroupMessage,
    photo: GroupPage.Media?,
    profiles: Map<String, FeedProfile>,
    web: GroupPageWeb,
    viewModel: GroupsViewModel,
    onClick: (() -> Unit)?,
) {
    LaunchedEffect(m.id) { viewModel.fetchProfiles(GroupChatMedia.profilesFor(m)) }
    Row(
        modifier = Modifier.fillMaxWidth()
            .then(if (onClick != null) Modifier.clickable(onClickLabel = "Open chat", onClick = onClick) else Modifier.semantics(mergeDescendants = true) {})
            .padding(horizontal = 14.dp, vertical = 12.dp),
    ) {
        GroupPageFace(m.senderPubkey, 34.dp, profiles, web)
        Column(Modifier.weight(1f).padding(start = 12.dp)) {
            Row {
                Text(
                    CleanMode.shown(viewModel.memberName(m.senderPubkey, profiles)), color = SecondaryText, fontSize = 12.sp,
                    fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f).padding(end = 8.dp),
                )
                Text(RelativeTime.numeric(m.createdAt, System.currentTimeMillis() / 1000), color = SecondaryText, fontSize = 12.sp)
            }
            Text(
                CleanMode.shown(MessageLine.of(m.content, profiles, GroupChatMedia.typed(m.media))),
                color = PrimaryText, fontSize = 14.sp, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 2.dp),
            )
        }
        if (photo != null) GroupPageTile(photo, Modifier.padding(start = 12.dp).size(46.dp).clip(RoundedCornerShape(8.dp)))
    }
}

@Composable
private fun HeldRow(label: String, onClick: () -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.fillMaxWidth().clickable(role = Role.Button, onClick = onClick)
            .semantics(mergeDescendants = true) { contentDescription = "$label. Reveal" }
            .padding(horizontal = 14.dp, vertical = 14.dp),
    ) {
        Icon(NostrVaultIcons.OutsideNetwork, null, tint = SecondaryText, modifier = Modifier.size(18.dp))
        Text(label, color = SecondaryText, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f).padding(horizontal = 8.dp))
        Text("Reveal", color = LocalNostrVaultColors.current.primaryText, fontSize = 13.sp, fontWeight = FontWeight.Bold)
    }
}
