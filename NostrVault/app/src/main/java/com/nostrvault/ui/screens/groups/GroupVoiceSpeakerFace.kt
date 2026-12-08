package com.nostrvault.ui.screens.groups

import android.os.SystemClock
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext
import coil.imageLoader
import coil.request.ImageRequest
import com.nostrvault.data.model.groups.GroupVoiceSpeakerPick
import com.nostrvault.service.groups.GroupVoiceService
import kotlinx.coroutines.delay

/**
 * The pubkey the voice circle shows, or null for the group picture
 * ([GroupVoiceSpeakerPick]). Re-picks on every speaker change and wakes
 * once at the pick's deadline (a dwell, hand-over or hold running out); no
 * timer runs while nothing is pending. Also fetches the profiles and warms
 * the pictures of everyone in the room you may be shown, so a new face
 * doesn't flash its placeholder when the room was joined from the bar
 * without opening the grid.
 */
@Composable
internal fun rememberSpeakerFace(
    inRoom: GroupVoiceService.State.InRoom?,
    viewModel: GroupVoiceViewModel,
    webFold: GroupWebFoldViewModel,
): String? {
    val trusted by webFold.trusted.collectAsState()
    val blocked by webFold.blocked.collectAsState()
    val own by webFold.own.collectAsState()
    val profiles by viewModel.profiles.collectAsState()
    val context = LocalContext.current
    var pick by remember(inRoom?.ref) { mutableStateOf(GroupVoiceSpeakerPick.NONE) }
    var tick by remember { mutableIntStateOf(0) }
    val people = inRoom?.people.orEmpty()
    val me = people.firstOrNull { it.isMe }?.pubkey
    val present = people.mapNotNullTo(HashSet()) { it.pubkey }
    val shows = { pk: String -> GroupVoiceSpeakerPick.showsFace(pk, trusted, blocked, own) }
    // Loudest first from LiveKit, then anyone else whose speaking flag is up.
    val speaking = (inRoom?.speakingOrder.orEmpty() + people.filter { it.speaking }.mapNotNull { it.pubkey }).distinct()

    LaunchedEffect(speaking, present, me, trusted, blocked, own, tick) {
        val now = SystemClock.elapsedRealtime()
        val next = GroupVoiceSpeakerPick.next(speaking, present, me, now, pick, shows)
        pick = next
        val others = GroupVoiceSpeakerPick.candidates(speaking, present, me, shows).any { it != next.shown }
        GroupVoiceSpeakerPick.deadline(next, others)?.let { at ->
            delay((at - now).coerceAtLeast(0L))
            tick++
        }
    }

    val faces = present.filter { it != me?.lowercase() && shows(it) }.sorted()
    LaunchedEffect(faces) { viewModel.fetchProfiles(faces) }
    val urls = faces.mapNotNull { profiles[it]?.pictureURL?.takeIf(String::isNotBlank) }
    LaunchedEffect(urls) {
        for (url in urls) context.imageLoader.enqueue(ImageRequest.Builder(context).data(url).size(128).build())
    }
    return if (inRoom == null) null else pick.shown
}
