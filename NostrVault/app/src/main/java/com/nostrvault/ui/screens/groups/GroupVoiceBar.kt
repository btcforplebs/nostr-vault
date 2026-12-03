package com.nostrvault.ui.screens.groups

import android.Manifest
import android.content.pm.PackageManager
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.service.groups.GroupVoiceService
import com.nostrvault.ui.components.OverlappingAvatars
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryGroupedBg
import com.nostrvault.ui.theme.SecondaryText

/**
 * The voice room bar at the top of a group's chat (group audio G4): shown
 * when the group's relay-signed 39000 has a `livekit` room (or we are in it).
 * Faces and a count when the relay's 39004 lists people (no 39004 or an
 * empty one: just "Voice room"), then Join, Joining…, or Open
 * once in. Join asks for the microphone first; without it you join muted.
 * Apple twin: Views/Groups/GroupVoiceBar.swift (G3).
 */
@Composable
fun GroupVoiceBar(
    ref: GroupRef,
    onOpenRoom: () -> Unit,
    viewModel: GroupVoiceViewModel = hiltViewModel(),
) {
    val voiceState by viewModel.state.collectAsState()
    val groupStates by viewModel.groupStates.collectAsState()
    val profiles by viewModel.profiles.collectAsState()
    val group = groupStates[ref]
    val here = voiceState.ref == ref
    if (group?.voice?.hasRoom != true && !here) return

    val context = LocalContext.current
    val askMic = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {
        // Granted or not: join. Without the microphone you're in, muted.
        viewModel.join(ref)
        onOpenRoom()
    }
    fun join() {
        val granted = ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
        if (granted) {
            viewModel.join(ref)
            onOpenRoom()
        } else {
            askMic.launch(Manifest.permission.RECORD_AUDIO)
        }
    }

    val inRoom = voiceState as? GroupVoiceService.State.InRoom
    val live = if (here && inRoom != null) inRoom.people.mapNotNull { it.pubkey } else group?.live.orEmpty()
    LaunchedEffect(live) { viewModel.fetchProfiles(live) }
    val accent = LocalNostrVaultColors.current.primary

    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 12.dp, vertical = 6.dp)
            .background(SecondaryGroupedBg, RoundedCornerShape(12.dp))
            .clickable(enabled = here) { onOpenRoom() }
            .padding(horizontal = 12.dp, vertical = 8.dp),
    ) {
        Icon(NostrVaultIcons.Waveform, null, tint = accent, modifier = Modifier.size(20.dp))
        Spacer(Modifier.width(10.dp))
        Column(Modifier.weight(1f)) {
            Text("Voice room", color = PrimaryText, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
            val failed = voiceState as? GroupVoiceService.State.Failed
            if (here && failed != null) {
                Text(failed.reason, color = ErrorRed, fontSize = 12.sp, maxLines = 2)
            } else {
                // Faces and a count only when someone is listed; otherwise the title alone.
                val count = GroupVoiceViewModel.countLine(live.size)
                if (count != null) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        OverlappingAvatars(pubkeys = live.take(5), profiles = profiles, size = 18.dp)
                        Spacer(Modifier.width(6.dp))
                        Text(count, color = SecondaryText, fontSize = 12.sp)
                    }
                }
            }
        }
        when {
            here && voiceState is GroupVoiceService.State.Joining ->
                CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
            here && inRoom != null -> TextButton(onClick = onOpenRoom) { Text("Open", color = accent, fontWeight = FontWeight.SemiBold) }
            here && voiceState is GroupVoiceService.State.Failed -> {
                TextButton(onClick = { viewModel.dismissFailure() }) { Text("OK", color = SecondaryText) }
                TextButton(onClick = { join() }) { Text("Try again", color = accent, fontWeight = FontWeight.SemiBold) }
            }
            else -> TextButton(onClick = { join() }) { Text("Join", color = accent, fontWeight = FontWeight.SemiBold) }
        }
    }
}
