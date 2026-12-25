package com.nostrvault.ui.screens.groups

import android.Manifest
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedButton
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
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.groups.GroupVoiceSpeakerPick
import com.nostrvault.service.groups.GroupVoiceService
import com.nostrvault.ui.components.AvatarImage
import com.nostrvault.ui.components.PermissionRefusedDialog
import com.nostrvault.ui.components.RefusedPermission
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.OnAccent
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryGroupedBg
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.SuccessGreen
import com.nostrvault.ui.theme.WindowBackground

/**
 * A group's voice room (group audio G4): who is in it (a green ring while
 * they speak, a slashed mic while muted), Mute / Unmute and Leave. A
 * listen-only pass (a public group you aren't a member of) says so and has
 * no Unmute. Minimize (or Back) leaves the room going: GroupVoiceInRoomBar
 * and the folded bar's CollapsedVoiceRoomButton mute and reopen it. A tap on
 * a person opens their profile over the room; Back returns here. An emoji
 * reaction shows on its sender's face where the mute icon sits. Apple twin: Views/Groups/GroupVoiceRoomView.swift (G3).
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun GroupVoiceRoomScreen(
    ref: GroupRef,
    onBack: () -> Unit,
    onProfileClick: (String) -> Unit = {},
    /** Play music: the Audio tab, the room minimized and still going (room music step 2). */
    onOpenAudio: () -> Unit = {},
    viewModel: GroupVoiceViewModel = hiltViewModel(),
    webFold: GroupWebFoldViewModel = hiltViewModel(),
) {
    val voiceState by viewModel.state.collectAsState()
    val groupStates by viewModel.groupStates.collectAsState()
    val profiles by viewModel.profiles.collectAsState()
    val here = voiceState.ref == ref
    val inRoom = (voiceState as? GroupVoiceService.State.InRoom)?.takeIf { here }
    val name = groupStates[ref]?.info?.name ?: ref.groupId
    val accent = LocalNostrVaultColors.current.primary
    var micRefused by remember { mutableStateOf(false) }
    val askMic = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) viewModel.setMuted(false) else micRefused = true
    }
    if (micRefused) PermissionRefusedDialog(RefusedPermission.MICROPHONE) { micRefused = false }
    val people = inRoom?.people.orEmpty()
    // Someone outside your web (or blocked) gets the group picture, so their picture host never learns you're here.
    val trusted by webFold.trusted.collectAsState()
    val blocked by webFold.blocked.collectAsState()
    val own by webFold.own.collectAsState()
    val groupPicture = groupStates[ref]?.info?.pictureUrl
    fun showsFace(p: GroupVoiceService.Person) = p.isMe || (p.pubkey != null && GroupVoiceSpeakerPick.showsFace(p.pubkey, trusted, blocked, own))
    val faces = rememberRoomFaces(ref, viewModel, webFold)
    LaunchedEffect(people.mapNotNull { it.pubkey }) { viewModel.fetchProfiles(people.mapNotNull { it.pubkey }) }

    Scaffold(
        topBar = {
            TopAppBar(
                title = {
                    Column {
                        Text(name, maxLines = 1, overflow = TextOverflow.Ellipsis, fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
                        Text("Voice room", fontSize = 12.sp, color = SecondaryText)
                    }
                },
                navigationIcon = {
                    IconButton(onClick = onBack) { Icon(NostrVaultIcons.Back, "Back", tint = accent) }
                },
                actions = {
                    // In the room, closing minimises it: the room keeps going
                    // and the "in a room" bar (or the folded bar's microphone)
                    // mutes and brings it back. Back does the same.
                    if (inRoom != null || (here && voiceState is GroupVoiceService.State.Joining)) {
                        TextButton(onClick = onBack, modifier = Modifier.semantics { contentDescription = "Minimize: keep the room going and close this" }) {
                            Icon(NostrVaultIcons.ChevronDown, null, tint = accent, modifier = Modifier.size(18.dp))
                            Spacer(Modifier.size(4.dp))
                            Text("Minimize", color = accent, fontWeight = FontWeight.SemiBold)
                        }
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = WindowBackground, titleContentColor = PrimaryText),
            )
        },
        containerColor = WindowBackground,
    ) { padding ->
        Column(Modifier.fillMaxSize().padding(padding).navigationBarsPadding()) {
            when {
                inRoom != null -> {
                    if (inRoom.reconnecting) Notice("Reconnecting…", SecondaryText)
                    if (!inRoom.canPublish) Notice("You're listening. Only members can talk.", SecondaryText)
                    if (inRoom.noMicPermission) Notice("Allow the microphone to talk.", ErrorRed)
                    VoiceRoomTalkingRow(inRoom, viewModel, webFold, profiles, groupPicture)
                    RoomMusicRow(inRoom, onOpenAudio)
                    Box(Modifier.weight(1f).fillMaxWidth()) {
                        LazyVerticalGrid(
                            columns = GridCells.Adaptive(96.dp),
                            modifier = Modifier.fillMaxSize().padding(horizontal = 12.dp),
                            verticalArrangement = Arrangement.spacedBy(16.dp),
                        ) {
                            items(people, key = { it.identity }) { p ->
                                PersonTile(p, viewModel.name(p, profiles), profiles, showsFace(p), groupPicture, faces.on(p.pubkey), onProfileClick)
                            }
                        }
                    }
                    RoomReactionBar(inRoom, viewModel)
                    Text(
                        "The group's relay runs this room, and its server can hear the audio.",
                        color = SecondaryText, fontSize = 11.sp, textAlign = TextAlign.Center,
                        modifier = Modifier.fillMaxWidth().padding(bottom = 8.dp),
                    )
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp),
                    ) {
                        if (inRoom.canPublish) {
                            OutlinedButton(
                                onClick = {
                                    when {
                                        !inRoom.muted -> viewModel.setMuted(true)
                                        viewModel.voice.hasMic() -> viewModel.setMuted(false)
                                        else -> askMic.launch(Manifest.permission.RECORD_AUDIO)
                                    }
                                },
                                modifier = Modifier.weight(1f),
                            ) {
                                Icon(if (inRoom.muted) NostrVaultIcons.MicOff else NostrVaultIcons.Mic, null, modifier = Modifier.size(18.dp))
                                Spacer(Modifier.size(6.dp))
                                Text(if (inRoom.muted) "Unmute" else "Mute")
                            }
                        } else {
                            OutlinedButton(onClick = {}, enabled = false, modifier = Modifier.weight(1f)) {
                                Icon(NostrVaultIcons.Headphones, null, modifier = Modifier.size(18.dp))
                                Spacer(Modifier.size(6.dp))
                                Text("Listening")
                            }
                        }
                        Button(
                            onClick = { viewModel.leave(); onBack() },
                            colors = ButtonDefaults.buttonColors(containerColor = ErrorRed, contentColor = OnAccent),
                            modifier = Modifier.weight(1f),
                        ) {
                            Icon(NostrVaultIcons.CallEnd, null, modifier = Modifier.size(18.dp))
                            Spacer(Modifier.size(6.dp))
                            Text("Leave")
                        }
                    }
                }
                here && voiceState is GroupVoiceService.State.Joining -> Centered {
                    CircularProgressIndicator(Modifier.size(32.dp), strokeWidth = 2.dp)
                    Spacer(Modifier.size(12.dp))
                    Text("Joining…", color = SecondaryText)
                }
                else -> Centered {
                    val failed = (voiceState as? GroupVoiceService.State.Failed)?.takeIf { here }
                    Text(failed?.reason ?: "You're not in this voice room.", color = if (failed != null) ErrorRed else SecondaryText, textAlign = TextAlign.Center)
                    Spacer(Modifier.size(16.dp))
                    Button(onClick = { viewModel.join(ref) }, colors = ButtonDefaults.buttonColors(containerColor = accent, contentColor = OnAccent)) {
                        Text(if (failed != null) "Try again" else "Join")
                    }
                }
            }
        }
    }
}

@Composable
private fun Notice(text: String, color: androidx.compose.ui.graphics.Color) {
    Text(
        text, color = color, fontSize = 13.sp, textAlign = TextAlign.Center,
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp),
    )
}

@Composable
private fun Centered(content: @Composable () -> Unit) {
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
        modifier = Modifier.fillMaxSize().padding(24.dp),
    ) { content() }
}

@Composable
private fun PersonTile(
    person: GroupVoiceService.Person,
    name: String,
    profiles: Map<String, FeedProfile>,
    showsFace: Boolean,
    groupPicture: String?,
    reaction: com.nostrvault.data.model.ReactionBurst.Face?,
    onProfileClick: (String) -> Unit,
) {
    // A tap opens the person's profile over the room; Back comes back here
    // and the room never stops (leave is only the Leave button).
    val target = GroupVoiceBar.profileTarget(person)
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        modifier = Modifier
            .fillMaxWidth()
            .clickable(enabled = target != null, onClickLabel = "Open profile") { target?.let(onProfileClick) }
            .clearAndSetSemantics {
                contentDescription = GroupVoiceBar.tileLabel(person, name)
                if (target != null) role = Role.Button
            },
    ) {
        Box(contentAlignment = Alignment.BottomEnd) {
            val ring = if (person.speaking) BorderStroke(3.dp, SuccessGreen) else BorderStroke(3.dp, androidx.compose.ui.graphics.Color.Transparent)
            Box(Modifier.border(ring, CircleShape).padding(4.dp)) {
                if (!showsFace) {
                    GroupPicture(groupPicture, 64.dp)
                } else if (person.pubkey != null) {
                    AvatarImage(url = profiles[person.pubkey]?.pictureURL, pubkey = person.pubkey, size = 64.dp, displayName = name)
                } else {
                    Box(Modifier.size(64.dp).background(SecondaryGroupedBg, CircleShape))
                }
            }
            // A reaction sits where the mute icon does, then fades and the icon comes back.
            if (reaction != null) {
                FaceReactionBadge(reaction)
            } else if (!person.micOn) {
                Box(Modifier.size(22.dp).background(SecondaryGroupedBg, CircleShape), contentAlignment = Alignment.Center) {
                    Icon(NostrVaultIcons.MicOff, "Muted", tint = SecondaryText, modifier = Modifier.size(14.dp))
                }
            }
        }
        Spacer(Modifier.size(6.dp))
        Text(name, color = PrimaryText, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}
