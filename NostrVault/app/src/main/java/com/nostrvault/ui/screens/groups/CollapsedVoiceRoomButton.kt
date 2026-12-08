package com.nostrvault.ui.screens.groups

import android.Manifest
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.unit.dp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.service.groups.GroupVoiceService
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.SuccessGreen

/**
 * The folded tab bar's stand-in for the "in a room" bar
 * ([GroupVoiceInRoomBar]): a small green disc with the microphone on it,
 * left of the now-playing disc. Tap mutes and unmutes, so the room keeps
 * going in the background while you scroll; hold for Open room and Leave. A
 * listen-only pass (or a join still connecting) opens the room instead.
 * Nothing at all when not in a room, so the folded bar is unchanged.
 * Apple twin: Views/Groups/CollapsedVoiceRoomButton.swift (#3288).
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun CollapsedVoiceRoomButton(
    onOpenRoom: (GroupRef) -> Unit,
    viewModel: GroupVoiceViewModel = hiltViewModel(),
) {
    val state by viewModel.state.collectAsState()
    val groupStates by viewModel.groupStates.collectAsState()
    val ref = state.ref ?: return
    val tap = GroupVoiceBar.collapsedTap(state) ?: return
    val haptic = LocalHapticFeedback.current
    var menu by remember { mutableStateOf(false) }
    val askMic = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) viewModel.setMuted(false)
    }
    val muted = (state as? GroupVoiceService.State.InRoom)?.muted == true
    val label = GroupVoiceBar.collapsedLabel(state)
    val groupName = groupStates[ref]?.info?.name?.takeIf { it.isNotEmpty() } ?: "Voice room"
    val speaking = GroupVoiceBar.anyoneSpeaking(state)

    Box {
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                // Someone is talking: a ring, like the room's avatars.
                .border(2.dp, SuccessGreen.copy(alpha = if (speaking) 0.9f else 0.35f), CircleShape)
                .padding(3.dp)
                .size(30.dp)
                .clip(CircleShape)
                .background(if (muted && tap == GroupVoiceBar.Tap.ToggleMute) ErrorRed else SuccessGreen)
                .combinedClickable(
                    onClickLabel = label,
                    onLongClickLabel = "Voice room options",
                    onClick = {
                        when (tap) {
                            GroupVoiceBar.Tap.OpenRoom -> onOpenRoom(ref)
                            GroupVoiceBar.Tap.ToggleMute -> when {
                                !muted -> viewModel.setMuted(true)
                                viewModel.voice.hasMic() -> viewModel.setMuted(false)
                                else -> askMic.launch(Manifest.permission.RECORD_AUDIO)
                            }
                        }
                    },
                    onLongClick = {
                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                        menu = true
                    },
                )
                .semantics {
                    contentDescription = label
                    stateDescription = groupName
                    customActions = listOf(
                        CustomAccessibilityAction("Open the voice room") { onOpenRoom(ref); true },
                        CustomAccessibilityAction("Leave the voice room") { viewModel.leave(); true },
                    )
                },
        ) {
            if (state is GroupVoiceService.State.Joining) {
                CircularProgressIndicator(Modifier.size(12.dp), color = Color.White, strokeWidth = 1.5.dp)
            } else {
                val icon = when (GroupVoiceBar.mic(state)) {
                    GroupVoiceBar.Mic.On -> NostrVaultIcons.Mic
                    GroupVoiceBar.Mic.Off -> NostrVaultIcons.MicOff
                    GroupVoiceBar.Mic.Listening -> NostrVaultIcons.Headphones
                }
                Icon(icon, contentDescription = null, tint = Color.White, modifier = Modifier.size(16.dp))
            }
        }
        DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
            DropdownMenuItem(
                text = { Text("Open room") },
                leadingIcon = { Icon(NostrVaultIcons.Waveform, null) },
                onClick = { menu = false; onOpenRoom(ref) },
            )
            DropdownMenuItem(
                text = { Text("Leave", color = ErrorRed) },
                leadingIcon = { Icon(NostrVaultIcons.CallEnd, null, tint = ErrorRed) },
                onClick = { menu = false; viewModel.leave() },
            )
        }
    }
}
