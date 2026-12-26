package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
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
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.groups.GroupAdminFrames
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.groups.GroupSend
import com.nostrvault.service.groups.GroupMuteRule
import com.nostrvault.service.groups.GroupService
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryGroupedBg
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.WindowBackground
import kotlinx.coroutines.launch

/**
 * Everything you can change about a group you're in, behind ⋯ on its page:
 * notifications, share, the admins' tools (GroupAdminSection), who invited
 * whom (GroupMemberTreeSection), and Leave.
 * Apple twin: Views/Groups/GroupManageView.swift.
 */
@Composable
internal fun GroupManageView(
    ref: GroupRef,
    name: String,
    state: GroupService.GroupState?,
    isAdmin: Boolean,
    profiles: Map<String, FeedProfile>,
    viewModel: GroupsViewModel,
    onEdit: () -> Unit,
    /** You left, or deleted it: the whole page closes. */
    onGone: () -> Unit,
    onBack: () -> Unit,
) {
    val removal = rememberGroupMemberRemoval(ref, isAdmin, profiles, viewModel)
    LaunchedEffect(state?.members) { viewModel.fetchProfiles(state?.members.orEmpty().map { it.pubkey }) }
    Scaffold(topBar = { GroupSubPageBar("Group settings", onBack) }, containerColor = WindowBackground) { padding ->
        Column(Modifier.fillMaxSize().padding(padding).verticalScroll(rememberScrollState()).navigationBarsPadding().padding(16.dp)) {
            Card { GroupNotificationsRow(ref, viewModel) }
            GroupShareRow(ref, name, viewModel)
            if (isAdmin && GroupAdminFrames.isFullAdmin(state?.admins, viewModel.groups.account)) {
                GroupAdminSection(ref, name, state?.info, viewModel, onEdit = onEdit, onDeleted = onGone)
            }
            Heading("Members")
            // Who invited whom, read-only; flat when the relay doesn't say.
            Card { GroupMemberTreeSection(ref, state?.members, state?.metadataLoaded == true, profiles, viewModel, removal.ask) }
            removal.failure?.let { Text(it, color = ErrorRed, fontSize = 13.sp, modifier = Modifier.padding(start = 4.dp, top = 6.dp)) }
            Spacer(Modifier.size(20.dp))
            Card { LeaveRow(ref, name, viewModel, onGone) }
        }
    }
}

@Composable
private fun LeaveRow(ref: GroupRef, name: String, viewModel: GroupsViewModel, onGone: () -> Unit) {
    var confirming by remember { mutableStateOf(false) }
    var leaving by remember { mutableStateOf(false) }
    var failure by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    if (leaving) CircularProgressIndicator(Modifier.size(22.dp), strokeWidth = 2.dp)
    else Text(
        "Leave group",
        color = if (viewModel.canSign) ErrorRed else SecondaryText,
        fontSize = 16.sp,
        modifier = Modifier.fillMaxWidth().clickable(enabled = viewModel.canSign) { confirming = true }.padding(vertical = 4.dp),
    )
    failure?.let { why ->
        Text(why, color = ErrorRed, fontSize = 13.sp, modifier = Modifier.padding(top = 8.dp))
        Text(
            "Remove from this list anyway", color = ErrorRed, fontSize = 15.sp,
            modifier = Modifier.padding(top = 8.dp).clickable { viewModel.groups.sending.forget(ref); onGone() },
        )
    }
    if (confirming) AlertDialog(
        onDismissRequest = { confirming = false },
        title = { Text("Leave $name?") },
        text = { Text("The group's relay is told you left, and it leaves your list.") },
        confirmButton = {
            TextButton(onClick = {
                confirming = false
                leaving = true
                failure = null
                scope.launch {
                    val result = viewModel.groups.sending.leave(ref)
                    leaving = false
                    if (result is GroupSend.State.Failed) failure = result.reason else onGone()
                }
            }) { Text("Leave group", color = ErrorRed) }
        },
        dismissButton = { TextButton(onClick = { confirming = false }) { Text("Cancel") } },
    )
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

/** The Notifications row: the setting in force, and a tap for the choices (GroupMuteMenu). */
@Composable
private fun GroupNotificationsRow(ref: GroupRef, viewModel: GroupsViewModel) {
    val settings by viewModel.muteSettings.collectAsState()
    // Re-read when a timed mute lapses, so the label goes back to On.
    val muted by viewModel.muted.collectAsState()
    var open by remember { mutableStateOf(false) }
    val now = System.currentTimeMillis() / 1000
    val label = remember(settings, muted, now / 60) { GroupMuteRule.label(settings[ref], now) }
    Box {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier.fillMaxWidth().clickable { open = true }.padding(vertical = 4.dp),
        ) {
            // "@" for Mentions only, as on Apple and web (UX pass 2026-12-09).
            Icon(groupMuteIcon(ref in muted, settings[ref], now), contentDescription = null, tint = SecondaryText, modifier = Modifier.size(18.dp))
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
