package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.service.groups.GroupVoiceService
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons

/**
 * The voice room's button in a group chat's top bar, beside ⓘ (it replaced the voice bar, Logen
 * 629af962): shown when the group's relay-signed 39000 has a `livekit` room, or we are in it.
 * Join, a spinner while joining, Open once in, Try again after a failure (the reason shows in
 * [GroupVoiceStatusRow]). Everyone joins muted; the microphone is asked for on the first Unmute (Logen 1ec19747).
 * Apple twin: Views/Groups/GroupVoiceBar.swift (G3), whose Join should move the same way.
 */
@Composable
fun GroupVoiceHeaderButton(
    ref: GroupRef,
    onOpenRoom: () -> Unit,
    viewModel: GroupVoiceViewModel = hiltViewModel(),
) {
    val voiceState by viewModel.state.collectAsState()
    val groupStates by viewModel.groupStates.collectAsState()
    val here = voiceState.ref == ref
    if (groupStates[ref]?.voice?.hasRoom != true && !here) return

    // Joins muted (Logen 1ec19747): the microphone is asked for on the first Unmute, not here.
    fun join() {
        viewModel.join(ref)
        onOpenRoom()
    }

    val accent = LocalNostrVaultColors.current.primary
    when {
        here && voiceState is GroupVoiceService.State.Joining ->
            Box(Modifier.size(48.dp), contentAlignment = Alignment.Center) {
                CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
            }
        here && voiceState is GroupVoiceService.State.InRoom -> VoiceButton("Open", accent, onOpenRoom)
        here && voiceState is GroupVoiceService.State.Failed -> VoiceButton("Try again", accent) { join() }
        else -> VoiceButton("Join", accent) { join() }
    }
}

@Composable
private fun VoiceButton(label: String, accent: androidx.compose.ui.graphics.Color, onClick: () -> Unit) {
    TextButton(onClick = onClick) {
        Icon(NostrVaultIcons.Waveform, contentDescription = null, tint = accent, modifier = Modifier.size(18.dp))
        Spacer(Modifier.width(4.dp))
        Text(label, color = accent, fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
    }
}
