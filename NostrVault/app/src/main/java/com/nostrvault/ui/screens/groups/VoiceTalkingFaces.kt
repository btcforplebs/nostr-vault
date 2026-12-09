package com.nostrvault.ui.screens.groups

import android.os.SystemClock
import androidx.compose.animation.Crossfade
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.zIndex
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.groups.GroupVoiceSpeakerPick
import com.nostrvault.data.model.groups.GroupVoiceTalkers
import com.nostrvault.service.groups.GroupVoiceService
import com.nostrvault.ui.components.AvatarImage
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.SuccessGreen
import com.nostrvault.ui.theme.WindowBackground
import kotlinx.coroutines.delay

/** Who is talking in [inRoom] ([GroupVoiceTalkers]), whose faces may show, and the line's names. */
internal class VoiceTalking(
    val talkers: GroupVoiceTalkers,
    val shows: (String) -> Boolean,
    private val profiles: Map<String, FeedProfile>,
) {
    val faces: List<String> get() = talkers.faces(shows)

    /** "Alice is talking", or null. [short]: the narrow bar ("Alice and 2 others"). */
    fun line(short: Boolean = false): String? =
        talkers.line({ pk -> profiles[pk]?.bestName ?: (pk.take(8) + "…") }, short)
}

/**
 * The talkers for the "in a room" bar and the room header (Logen 1ec19747).
 * Re-picks on every speaker change and wakes once at [GroupVoiceTalkers.deadline];
 * no timer runs while nothing is pending. Apple twin: VoiceTalkingFaces.swift (#3343).
 */
@Composable
internal fun rememberVoiceTalking(
    inRoom: GroupVoiceService.State.InRoom?,
    viewModel: GroupVoiceViewModel,
    webFold: GroupWebFoldViewModel,
): VoiceTalking {
    val trusted by webFold.trusted.collectAsState()
    val blocked by webFold.blocked.collectAsState()
    val own by webFold.own.collectAsState()
    val profiles by viewModel.profiles.collectAsState()
    var talkers by remember(inRoom?.ref) { mutableStateOf(GroupVoiceTalkers()) }
    var tick by remember { mutableIntStateOf(0) }
    val people = inRoom?.people.orEmpty()
    val me = people.firstOrNull { it.isMe }?.pubkey
    val present = people.mapNotNullTo(HashSet()) { it.pubkey }
    val shows = { pk: String -> GroupVoiceSpeakerPick.showsFace(pk, trusted, blocked, own) }
    // Loudest first from LiveKit, then anyone else whose speaking flag is up.
    val speaking = (inRoom?.speakingOrder.orEmpty() + people.filter { it.speaking }.mapNotNull { it.pubkey }).distinct()

    LaunchedEffect(speaking, present, me, trusted, blocked, own, tick) {
        val now = SystemClock.elapsedRealtime()
        val next = talkers.next(speaking, present, me, now, shows)
        talkers = next
        next.deadline?.let { at ->
            delay((at - now).coerceAtLeast(0L) + 20)
            tick++
        }
    }
    val named = talkers.talkers
    LaunchedEffect(named) { viewModel.fetchProfiles(named) }
    return VoiceTalking(if (inRoom == null) GroupVoiceTalkers() else talkers, shows, profiles)
}

/**
 * Up to three talkers' faces, overlapped, each ringed green. Only people
 * outside your web talking: the group picture, never theirs. Nobody talking:
 * the green waveform the bar always had. Apple twin: VoiceTalkingFaces.swift.
 */
@Composable
internal fun VoiceTalkingFaces(
    talking: VoiceTalking,
    profiles: Map<String, FeedProfile>,
    groupPicture: String?,
    size: Dp = 40.dp,
    modifier: Modifier = Modifier,
) {
    val faces = talking.faces
    val mode = when {
        faces.isNotEmpty() -> faces
        talking.talkers.talkers.isNotEmpty() -> GROUP
        else -> NOBODY
    }
    Crossfade(mode, animationSpec = tween(GroupVoiceSpeakerPick.FADE_MS), label = "voiceTalkers", modifier = modifier.clearAndSetSemantics { }) { shown ->
        when (shown) {
            NOBODY -> Box(Modifier.size(size).background(SuccessGreen, CircleShape), contentAlignment = Alignment.Center) {
                Icon(NostrVaultIcons.Waveform, null, tint = Color.White, modifier = Modifier.size(size / 2))
            }
            GROUP -> Box(Modifier.size(size).clip(CircleShape).border(2.dp, SuccessGreen, CircleShape)) { GroupPicture(groupPicture, size) }
            else -> {
                val face = if (shown.size == 1) size else size * 0.8f
                val step = face * 0.62f
                Box(Modifier.size(width = face + step * (shown.size - 1), height = size), contentAlignment = Alignment.CenterStart) {
                    shown.forEachIndexed { i, pk ->
                        Box(
                            Modifier
                                .offset(x = step * i)
                                .zIndex((shown.size - i).toFloat())
                                .size(face)
                                .background(WindowBackground, CircleShape)
                                .border(2.dp, SuccessGreen, CircleShape)
                                .padding(2.dp),
                            contentAlignment = Alignment.Center,
                        ) {
                            AvatarImage(url = profiles[pk]?.pictureURL, pubkey = pk, size = face - 4.dp, displayName = profiles[pk]?.bestName)
                        }
                    }
                }
            }
        }
    }
}

private val NOBODY = listOf("\u0000nobody")
private val GROUP = listOf("\u0000group")

/**
 * Under the room's header: the same faces and line as the "in a room" bar,
 * in the long form ("Alice, Bob and 2 others are talking"); muted and nobody
 * talking, how to talk (Logen 1ec19747). Apple twin: GroupVoiceRoomView (#3343).
 */
@Composable
internal fun VoiceRoomTalkingRow(
    inRoom: GroupVoiceService.State.InRoom,
    viewModel: GroupVoiceViewModel,
    webFold: GroupWebFoldViewModel,
    profiles: Map<String, FeedProfile>,
    groupPicture: String?,
) {
    val talking = rememberVoiceTalking(inRoom, viewModel, webFold)
    val line = talking.line()
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.padding(horizontal = 16.dp, vertical = 6.dp),
    ) {
        VoiceTalkingFaces(talking, profiles, groupPicture, size = 28.dp)
        Spacer(Modifier.size(8.dp))
        Text(
            text = line ?: if (inRoom.muted && inRoom.canPublish) "You joined muted. Tap the microphone to talk." else "Nobody is talking",
            color = if (line != null) SuccessGreen else SecondaryText,
            fontSize = 13.sp,
            fontWeight = if (line != null) FontWeight.SemiBold else FontWeight.Normal,
            maxLines = 2,
        )
    }
}
