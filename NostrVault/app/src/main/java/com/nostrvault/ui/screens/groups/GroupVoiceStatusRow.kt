package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.service.groups.GroupVoiceService
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.SecondaryText

/**
 * "In voice" under a group chat's top bar: faces and a count when the relay's 39004 (or the room
 * we are in) lists people, or why joining failed. Nothing when the room is empty or unknown; the
 * Join button lives in the top bar (GroupVoiceHeaderButton). Tapping it opens the room once in.
 * Faces of people outside your web show the group's picture ([GroupPresenceFaceRow]).
 */
@Composable
fun GroupVoiceStatusRow(
    ref: GroupRef,
    onOpenRoom: () -> Unit,
    viewModel: GroupVoiceViewModel = hiltViewModel(),
    webFold: GroupWebFoldViewModel = hiltViewModel(),
) {
    val voiceState by viewModel.state.collectAsState()
    val groupStates by viewModel.groupStates.collectAsState()
    val profiles by viewModel.profiles.collectAsState()
    // Faces outside your web show the group's picture (GroupPresenceFaces).
    val trusted by webFold.trusted.collectAsState()
    val blocked by webFold.blocked.collectAsState()
    val own by webFold.own.collectAsState()
    val here = voiceState.ref == ref
    val inRoom = voiceState as? GroupVoiceService.State.InRoom
    val live = if (here && inRoom != null) inRoom.people.mapNotNull { it.pubkey } else groupStates[ref]?.live.orEmpty()
    LaunchedEffect(live) { viewModel.fetchProfiles(live) }
    val failed = (voiceState as? GroupVoiceService.State.Failed)?.takeIf { here }
    val count = GroupVoiceViewModel.countLine(live.size)
    if (failed == null && count == null) return

    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .clickable(enabled = here && inRoom != null) { onOpenRoom() }
            .padding(horizontal = 16.dp, vertical = 4.dp),
    ) {
        Icon(NostrVaultIcons.Waveform, null, tint = LocalNostrVaultColors.current.primary, modifier = Modifier.size(14.dp))
        Spacer(Modifier.width(6.dp))
        if (failed != null) {
            Text(failed.reason, color = ErrorRed, fontSize = 12.sp, maxLines = 2, modifier = Modifier.weight(1f))
            TextButton(onClick = { viewModel.dismissFailure() }) { Text("OK", color = SecondaryText, fontSize = 12.sp) }
        } else if (count != null) {
            GroupPresenceFaceRow(live, profiles, groupStates[ref]?.info?.pictureUrl, trusted, blocked, own)
            Spacer(Modifier.width(6.dp))
            Text("In voice · ${live.size}", color = SecondaryText, fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}
