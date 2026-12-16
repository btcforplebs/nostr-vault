package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.groups.GroupAdminFrames
import com.nostrvault.data.model.groups.GroupMember
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.groups.GroupSend
import com.nostrvault.ui.components.AvatarImage
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryGroupedBg
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.WindowBackground
import kotlinx.coroutines.launch

/**
 * A group's name, about, admins and members (a read-only tree of who invited
 * whom, GroupMemberTreeSection), Invite a friend (GroupShareRow), and Leave (groups rebuild D3).
 * Someone in the relay-signed 39001 also gets the admin tools
 * (GroupAdminSection) and Remove on each member. Apple twin: Views/Groups/GroupInfoView.swift.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun GroupInfoScreen(
    ref: GroupRef,
    /** Left (or removed here): back out past the chat too. */
    onLeft: () -> Unit,
    onBack: () -> Unit,
    /** An admin's Edit group. */
    onEdit: () -> Unit = {},
    viewModel: GroupsViewModel = hiltViewModel(),
) {
    val entries by viewModel.entries.collectAsState()
    val states by viewModel.states.collectAsState()
    val profiles by viewModel.profiles.collectAsState()
    val state = states[ref]
    val info = state?.info
    var confirming by remember { mutableStateOf(false) }
    var leaving by remember { mutableStateOf(false) }
    var leaveFailure by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    val name = GroupsViewModel.displayName(ref, entries, states)
    val isAdmin = viewModel.canSign && GroupAdminFrames.isAdmin(state?.admins, viewModel.groups.account)
    var removing by remember { mutableStateOf<String?>(null) }
    var removeFailure by remember { mutableStateOf<String?>(null) }
    // Remove on a member's row: admins only, never yourself (Leave does that).
    val onRemove: ((String) -> Unit)? = if (isAdmin) { { pk -> if (pk != viewModel.groups.account) removing = pk } } else null
    LaunchedEffect(state?.admins, state?.members) {
        viewModel.fetchProfiles((state?.admins.orEmpty() + state?.members.orEmpty()).map { it.pubkey }.distinct())
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Group info", fontSize = 17.sp, fontWeight = FontWeight.SemiBold) },
                navigationIcon = {
                    IconButton(onClick = onBack) { Icon(NostrVaultIcons.Back, "Back", tint = LocalNostrVaultColors.current.primary) }
                },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = WindowBackground, titleContentColor = PrimaryText),
            )
        },
        containerColor = WindowBackground,
    ) { padding ->
        Column(Modifier.fillMaxSize().padding(padding).verticalScroll(rememberScrollState()).padding(16.dp)) {
            Card {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    GroupPicture(info?.pictureUrl, 64.dp)
                    Spacer(Modifier.width(14.dp))
                    Column {
                        Text(name, color = PrimaryText, fontSize = 18.sp, fontWeight = FontWeight.SemiBold)
                        SelectionContainer {
                            Text(ref.shareId, color = SecondaryText, fontSize = 12.sp, fontFamily = FontFamily.Monospace)
                        }
                    }
                }
                if (!info?.about.isNullOrEmpty()) Text(info!!.about, color = PrimaryText, fontSize = 14.sp, modifier = Modifier.padding(top = 12.dp))
                val flags = listOfNotNull(
                    "Private: only members can read it.".takeIf { info?.isPrivate == true },
                    "Closed: people join with an invite code.".takeIf { info?.isClosed == true },
                )
                if (flags.isNotEmpty()) Text(flags.joinToString(" "), color = SecondaryText, fontSize = 13.sp, modifier = Modifier.padding(top = 8.dp))
            }
            Heading("Admins")
            Card { People(state?.admins, state?.metadataLoaded == true, "The relay doesn't show this group's admins.", profiles, viewModel) }
            Heading("Members")
            // Who invited whom, read-only (GroupMemberTreeSection); flat when the relay doesn't say.
            Card { GroupMemberTreeSection(ref, state?.members, state?.metadataLoaded == true, profiles, viewModel, onRemove) }
            removeFailure?.let { Text("Not removed: $it", color = ErrorRed, fontSize = 13.sp, modifier = Modifier.padding(start = 4.dp, top = 6.dp)) }
            GroupShareRow(ref, name, viewModel.groups.relayKey(ref.relayUrl))
            if (isAdmin && GroupAdminFrames.isFullAdmin(state?.admins, viewModel.groups.account)) GroupAdminSection(ref, name, info, viewModel, onEdit = onEdit, onDeleted = onLeft)
            Heading("Notifications")
            Card { GroupNotificationsRow(ref, viewModel) }
            Spacer(Modifier.size(20.dp))
            Card {
                if (leaving) CircularProgressIndicator(Modifier.size(22.dp), strokeWidth = 2.dp)
                else Text(
                    "Leave group",
                    color = if (viewModel.canSign) ErrorRed else SecondaryText,
                    fontSize = 16.sp,
                    modifier = Modifier.fillMaxWidth().clickable(enabled = viewModel.canSign) { confirming = true }.padding(vertical = 4.dp),
                )
                leaveFailure?.let { why ->
                    Text(why, color = ErrorRed, fontSize = 13.sp, modifier = Modifier.padding(top = 8.dp))
                    Text(
                        "Remove from this list anyway",
                        color = ErrorRed,
                        fontSize = 15.sp,
                        modifier = Modifier.padding(top = 8.dp).clickable { viewModel.groups.sending.forget(ref); onLeft() },
                    )
                }
            }
        }
    }

    removing?.let { pk ->
        GroupRemoveMemberDialog(
            name = viewModel.memberName(pk, profiles),
            onConfirm = {
                removing = null
                removeFailure = null
                scope.launch { removeFailure = viewModel.groups.admin.remove(ref, pk) }
            },
            onDismiss = { removing = null },
        )
    }

    if (confirming) {
        AlertDialog(
            onDismissRequest = { confirming = false },
            title = { Text("Leave $name?") },
            text = { Text("The group's relay is told you left, and it leaves your list.") },
            confirmButton = {
                TextButton(onClick = {
                    confirming = false
                    leaving = true
                    leaveFailure = null
                    scope.launch {
                        val result = viewModel.groups.sending.leave(ref)
                        leaving = false
                        if (result is GroupSend.State.Failed) leaveFailure = result.reason else onLeft()
                    }
                }) { Text("Leave group", color = ErrorRed) }
            },
            dismissButton = { TextButton(onClick = { confirming = false }) { Text("Cancel") } },
        )
    }
}

@Composable
private fun Card(content: @Composable () -> Unit) {
    Column(
        Modifier.fillMaxWidth().background(SecondaryGroupedBg, RoundedCornerShape(12.dp)).padding(horizontal = 16.dp, vertical = 12.dp),
    ) { content() }
}

@Composable
private fun Heading(text: String) {
    Text(text, color = SecondaryText, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(start = 4.dp, top = 20.dp, bottom = 6.dp))
}

@Composable
private fun People(
    list: List<GroupMember>?,
    loaded: Boolean,
    hidden: String,
    profiles: Map<String, FeedProfile>,
    viewModel: GroupsViewModel,
    onRemove: ((String) -> Unit)? = null,
) {
    when {
        !list.isNullOrEmpty() -> list.forEach { member ->
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(vertical = 6.dp)) {
                val profile = profiles[member.pubkey]
                AvatarImage(url = profile?.pictureURL, pubkey = member.pubkey, size = 28.dp, displayName = profile?.bestName)
                Spacer(Modifier.width(10.dp))
                Text(viewModel.memberName(member.pubkey, profiles), color = PrimaryText, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                if (member.roles.isNotEmpty()) Text(member.roles.joinToString(", "), color = SecondaryText, fontSize = 12.sp)
                if (onRemove != null && member.pubkey != viewModel.groups.account) Text(
                    "Remove", color = ErrorRed, fontSize = 13.sp,
                    modifier = Modifier.padding(start = 10.dp).clickable { onRemove(member.pubkey) }.padding(4.dp),
                )
            }
        }
        loaded -> Text(if (list == null) hidden else "None", color = SecondaryText)
        else -> CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
    }
}

/** Group info's Notifications row: the setting in force, and a tap for the choices (GroupMuteMenu). */
@Composable
private fun GroupNotificationsRow(ref: GroupRef, viewModel: GroupsViewModel) {
    val settings by viewModel.muteSettings.collectAsState()
    // Re-read when a timed mute lapses, so the label goes back to On.
    val muted by viewModel.muted.collectAsState()
    var open by remember { mutableStateOf(false) }
    val now = System.currentTimeMillis() / 1000
    val label = remember(settings, muted, now / 60) { com.nostrvault.service.groups.GroupMuteRule.label(settings[ref], now) }
    androidx.compose.foundation.layout.Box {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier.fillMaxWidth().clickable { open = true }.padding(vertical = 4.dp),
        ) {
            Icon(
                // "@" for Mentions only, as on Apple and web (UX pass 2026-12-09).
                when {
                    ref in muted -> NostrVaultIcons.NotificationsMuted
                    com.nostrvault.service.groups.GroupMuteRule.effective(settings[ref], now).mode ==
                        com.nostrvault.service.groups.GroupMuteSetting.Mode.MENTIONS -> NostrVaultIcons.At
                    else -> NostrVaultIcons.Notifications
                },
                contentDescription = null,
                tint = SecondaryText,
                modifier = Modifier.size(18.dp),
            )
            Spacer(Modifier.width(10.dp))
            Text("Notifications", color = PrimaryText, fontSize = 16.sp, modifier = Modifier.weight(1f))
            Text(label, color = SecondaryText, fontSize = 15.sp)
        }
        GroupMuteMenu(
            expanded = open,
            current = settings[ref],
            onPick = { viewModel.mute.set(ref, it) },
            onDismiss = { open = false },
        )
    }
}
