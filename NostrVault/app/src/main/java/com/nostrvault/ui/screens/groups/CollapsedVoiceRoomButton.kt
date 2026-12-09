package com.nostrvault.ui.screens.groups

import android.Manifest
import androidx.compose.animation.Crossfade
import androidx.compose.animation.core.tween
import androidx.compose.foundation.layout.offset
import com.nostrvault.data.model.groups.GroupVoiceSpeakerPick
import com.nostrvault.ui.components.AvatarImage
import com.nostrvault.ui.theme.SecondaryText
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
import com.nostrvault.ui.theme.WindowBackground

/**
 * The folded tab bar's stand-in for the "in a room" bar
 * ([GroupVoiceInRoomBar]): a small green disc with the microphone on it,
 * left of the now-playing disc. Tap mutes and unmutes, so the room keeps
 * going in the background while you scroll; hold for Open room and Leave. A
 * listen-only pass (or a join still connecting) opens the room instead.
 * Nothing at all when not in a room, so the folded bar is unchanged. The
 * circle shows whoever is talking ([GroupVoiceSpeakerPick]: never you, never
 * someone outside your web), else the group picture; the microphone is a
 * badge and the ring turns red while muted.
 * Apple twin: Views/Groups/CollapsedVoiceRoomButton.swift (#3288).
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun CollapsedVoiceRoomButton(
    onOpenRoom: (GroupRef) -> Unit,
    viewModel: GroupVoiceViewModel = hiltViewModel(),
    webFold: GroupWebFoldViewModel = hiltViewModel(),
) {
    val state by viewModel.state.collectAsState()
    val groupStates by viewModel.groupStates.collectAsState()
    val profiles by viewModel.profiles.collectAsState()
    val ref = state.ref ?: return
    val tap = GroupVoiceBar.collapsedTap(state) ?: return
    val haptic = LocalHapticFeedback.current
    var menu by remember { mutableStateOf(false) }
    val askMic = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) viewModel.setMuted(false)
    }
    val inRoom = state as? GroupVoiceService.State.InRoom
    val muted = inRoom?.muted == true
    val label = GroupVoiceBar.collapsedLabel(state)
    val groupName = groupStates[ref]?.info?.name?.takeIf { it.isNotEmpty() } ?: "Voice room"
    val groupPicture = groupStates[ref]?.info?.pictureUrl
    val speaking = GroupVoiceBar.anyoneSpeaking(state)
    val face = rememberSpeakerFace(inRoom, viewModel, webFold)
    val faceName = face?.let { viewModel.name(GroupVoiceService.Person(it, it, isMe = false, speaking = true, micOn = true), profiles) }
    val redRing = muted && tap == GroupVoiceBar.Tap.ToggleMute

    Box {
        Box(
            modifier = Modifier
                // Muted: a red ring. Someone talking: a bright green one, like the room's avatars.
                .border(2.dp, if (redRing) ErrorRed else SuccessGreen.copy(alpha = if (speaking) 0.9f else 0.35f), CircleShape)
                .padding(3.dp)
                .size(36.dp) // Apple CollapsedVoiceRoomButton.size (UX pass 2026-12-09)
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
                    stateDescription = if (faceName != null) "$groupName, $faceName talking" else groupName
                    customActions = listOf(
                        CustomAccessibilityAction("Open the voice room") { onOpenRoom(ref); true },
                        CustomAccessibilityAction("Leave the voice room") { viewModel.leave(); true },
                    )
                },
        ) {
            // Whoever is talking (GroupVoiceSpeakerPick), else the group picture; a 0.2 s crossfade between them.
            Crossfade(targetState = face, animationSpec = tween(GroupVoiceSpeakerPick.FADE_MS), label = "voice face") { pk ->
                if (pk == null) GroupPicture(groupPicture, 36.dp)
                else AvatarImage(url = profiles[pk]?.pictureURL, pubkey = pk, size = 36.dp, displayName = faceName)
            }
            if (state is GroupVoiceService.State.Joining) {
                Box(Modifier.matchParentSize().clip(CircleShape).background(Color.Black.copy(alpha = 0.35f)), contentAlignment = Alignment.Center) {
                    CircularProgressIndicator(Modifier.size(12.dp), color = Color.White, strokeWidth = 1.5.dp)
                }
            } else {
                // The microphone moves to a badge: green on, red muted, headphones listening.
                val mic = GroupVoiceBar.mic(state)
                val icon = when (mic) {
                    GroupVoiceBar.Mic.On -> NostrVaultIcons.Mic
                    GroupVoiceBar.Mic.Off -> NostrVaultIcons.MicOff
                    GroupVoiceBar.Mic.Listening -> NostrVaultIcons.Headphones
                }
                val badge = when (mic) {
                    GroupVoiceBar.Mic.On -> SuccessGreen
                    GroupVoiceBar.Mic.Off -> ErrorRed
                    GroupVoiceBar.Mic.Listening -> SecondaryText
                }
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier.align(Alignment.BottomEnd).offset(3.dp, 3.dp).size(14.dp).clip(CircleShape).background(badge)
                        .border(1.5.dp, WindowBackground, CircleShape), // outlined against the page, as Apple
                ) {
                    Icon(icon, contentDescription = null, tint = Color.White, modifier = Modifier.size(9.dp))
                }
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
