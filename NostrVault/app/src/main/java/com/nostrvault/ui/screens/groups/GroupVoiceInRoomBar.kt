package com.nostrvault.ui.screens.groups

import android.Manifest
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntRect
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupPositionProvider
import androidx.compose.ui.window.PopupProperties
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.service.groups.GroupVoiceService
import com.nostrvault.service.music.MusicPlayer
import com.nostrvault.ui.navigation.FloatingButtonRow
import com.nostrvault.ui.navigation.VoiceBarInset
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.SuccessGreen
import com.nostrvault.ui.theme.Surface1
import com.nostrvault.ui.theme.lightOr

/**
 * The "in a room" bar above the tab bar while a group voice room keeps going
 * in the background (the room screen's Minimize, or Back): which group, the
 * microphone, and a tap anywhere else to open the room again. A hold opens
 * the emoji bar above it to react; there is no Leave here (the room has it). Same
 * height and shape as the music mini player, and it sits above it when both
 * show. Nothing when not in a room. Apple twin:
 * Views/Groups/GroupVoiceInRoomBar.swift (G3).
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun GroupVoiceInRoomBar(
    onOpenRoom: (GroupRef) -> Unit,
    modifier: Modifier = Modifier,
    viewModel: GroupVoiceViewModel = hiltViewModel(),
    webFold: GroupWebFoldViewModel = hiltViewModel(),
) {
    val state by viewModel.state.collectAsState()
    val groupStates by viewModel.groupStates.collectAsState()
    val ref = state.ref
    if (ref == null || !GroupVoiceBar.isActive(state)) return
    // On screen: the return pill and the feed's end move up clear of it, and back down when it goes.
    DisposableEffect(Unit) {
        VoiceBarInset.showing = true
        onDispose { VoiceBarInset.showing = false }
    }
    val inRoom = state as? GroupVoiceService.State.InRoom
    // Who is talking (Logen 1ec19747): up to 3 faces and "Alice is talking", else the waveform and the status.
    val talking = rememberVoiceTalking(inRoom, viewModel, webFold)
    val talkingLine = talking.line(short = true)
    val profiles by viewModel.profiles.collectAsState()
    val askMic = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) viewModel.setMuted(false)
    }
    val name = groupStates[ref]?.info?.name?.takeIf { it.isNotEmpty() } ?: "Voice room"
    // Music loaded too: sit above its mini player, as Apple's dock stacks them.
    val track by MusicPlayer.current.collectAsState()
    val lift = if (track != null) FloatingButtonRow.miniPlayerHeight + VoiceBarInset.stackGap else 0.dp
    // Hold the bar to react (Logen go e11876a8); leaving is the room's own Leave button.
    val canReact = GroupVoiceBar.canReact(state)
    val haptic = LocalHapticFeedback.current
    var reacting by remember { mutableStateOf(false) }
    var picker by remember { mutableStateOf(false) }
    if (picker && canReact) {
        VoiceReactionPicker(
            onDismiss = { picker = false },
            onPick = { sendVoiceReaction(viewModel, it) },
            onPickCustom = { sendVoiceReaction(viewModel, it.content, it) },
        )
    }

    Box(
        modifier = modifier
            .padding(bottom = lift)
            .fillMaxWidth()
            .padding(horizontal = 12.dp)
            .height(FloatingButtonRow.miniPlayerHeight)
            .clip(RoundedCornerShape(26.dp))
            .background(lightOr(Surface1, Color(0xFF1E1E22)).copy(alpha = 0.96f))
            .border(1.dp, SuccessGreen.copy(alpha = 0.55f), RoundedCornerShape(26.dp))
            .combinedClickable(
                onClickLabel = "Open the voice room",
                onLongClickLabel = if (canReact) "React" else null,
                onClick = { onOpenRoom(ref) },
                onLongClick = if (canReact) { { haptic.performHapticFeedback(HapticFeedbackType.LongPress); reacting = true } } else null,
            ),
    ) {
        if (reacting && canReact) {
            Popup(popupPositionProvider = AboveAnchor, onDismissRequest = { reacting = false }, properties = PopupProperties(focusable = true)) {
                VoiceReactionBar(
                    onPick = { e -> sendVoiceReaction(viewModel, e); reacting = false },
                    onMore = { reacting = false; picker = true },
                    modifier = Modifier
                        .padding(horizontal = 12.dp)
                        .clip(RoundedCornerShape(28.dp))
                        .background(lightOr(Surface1, Color(0xFF1E1E22)))
                        .border(1.dp, SuccessGreen.copy(alpha = 0.55f), RoundedCornerShape(28.dp))
                        .padding(horizontal = 6.dp, vertical = 6.dp),
                )
            }
        }
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxSize().padding(start = 4.dp, end = 2.dp)) {
            if (inRoom == null) {
                Box(Modifier.size(40.dp).background(SuccessGreen, CircleShape), contentAlignment = Alignment.Center) {
                    CircularProgressIndicator(Modifier.size(16.dp), color = Color.White, strokeWidth = 2.dp)
                }
            } else {
                VoiceTalkingFaces(talking, profiles, groupStates[ref]?.info?.pictureUrl, size = 40.dp)
            }
            Spacer(Modifier.width(8.dp))
            Column(Modifier.weight(1f)) {
                Text(name, color = PrimaryText, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(
                    talkingLine ?: GroupVoiceBar.status(state),
                    color = if (talkingLine != null) SuccessGreen else SecondaryText,
                    fontSize = 12.sp,
                    fontWeight = if (talkingLine != null) FontWeight.Medium else FontWeight.Normal,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            if (inRoom != null && GroupVoiceBar.canToggleMute(state)) {
                IconButton(
                    onClick = {
                        when {
                            !inRoom.muted -> viewModel.setMuted(true)
                            viewModel.voice.hasMic() -> viewModel.setMuted(false)
                            else -> askMic.launch(Manifest.permission.RECORD_AUDIO)
                        }
                    },
                    modifier = Modifier.size(44.dp),
                ) {
                    Icon(
                        if (inRoom.muted) NostrVaultIcons.MicOff else NostrVaultIcons.Mic,
                        contentDescription = if (inRoom.muted) "Unmute" else "Mute",
                        tint = if (inRoom.muted) ErrorRed else PrimaryText,
                    )
                }
            }
        }
    }
}

/** The emoji bar sits just above the mini bar, centred on it and kept on screen. */
private object AboveAnchor : PopupPositionProvider {
    override fun calculatePosition(anchorBounds: IntRect, windowSize: IntSize, layoutDirection: LayoutDirection, popupContentSize: IntSize): IntOffset {
        val x = (anchorBounds.left + (anchorBounds.width - popupContentSize.width) / 2)
            .coerceIn(0, (windowSize.width - popupContentSize.width).coerceAtLeast(0))
        val y = (anchorBounds.top - popupContentSize.height - 16).coerceAtLeast(0)
        return IntOffset(x, y)
    }
}
