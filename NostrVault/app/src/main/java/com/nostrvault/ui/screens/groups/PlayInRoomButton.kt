package com.nostrvault.ui.screens.groups

import android.Manifest
import android.widget.Toast
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AssistChip
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.groups.NowPlayingWire
import com.nostrvault.service.groups.GroupVoiceService
import com.nostrvault.service.groups.RoomMusicChoice
import com.nostrvault.ui.theme.LocalNostrVaultColors
import dagger.hilt.EntryPoint
import dagger.hilt.InstallIn
import dagger.hilt.android.EntryPointAccessors
import dagger.hilt.components.SingletonComponent

@EntryPoint
@InstallIn(SingletonComponent::class)
interface RoomMusicEntryPoint {
    fun groupVoiceService(): GroupVoiceService
}

/**
 * "Play in room" (room music step 2, Tod b75fb45d): on each Audio song row and in the player, shown only while you
 * are in a voice room and may talk, and nobody else's song is on. A tap mixes [choice] into your microphone track
 * and tells the room (`nv.nowplaying`); on the song you're already playing it reads "In room" and a tap stops it.
 * A normal tap or Play is untouched: it still loads paused while the room is live (RoomAudioGuard).
 * Web twin: PlayInRoomButton.jsx; Apple: PlayInRoomButton.swift.
 */
@Composable
fun PlayInRoomButton(choice: () -> RoomMusicChoice?, modifier: Modifier = Modifier, chip: Boolean = false) {
    val context = LocalContext.current
    val voice = remember { EntryPointAccessors.fromApplication(context.applicationContext, RoomMusicEntryPoint::class.java).groupVoiceService() }
    val state by voice.state.collectAsState()
    val room = state as? GroupVoiceService.State.InRoom ?: return
    val mine = room.music
    val c = choice() ?: return
    val playingThis = mine != null && mine.title == c.title && mine.link == c.link
    if (!room.canPublish || (!playingThis && NowPlayingWire.shown(room.nowPlaying) != null)) return
    val start = {
        if (!voice.playMusic(c)) Toast.makeText(context, "Couldn't play it in the room", Toast.LENGTH_SHORT).show()
    }
    val askMic = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted -> if (granted) start() }
    val onClick: () -> Unit = {
        when {
            playingThis -> voice.stopMusic()
            voice.hasMic() -> start()
            else -> askMic.launch(Manifest.permission.RECORD_AUDIO)
        }
    }
    val label = if (playingThis) "♪ In room" else "▶ Room"
    val description = if (playingThis) "Stop playing in the voice room" else "Play in the voice room"
    if (chip) {
        AssistChip(
            onClick = onClick,
            label = { Text(if (playingThis) "Stop in room" else "Play in room") },
            modifier = modifier.semantics { contentDescription = description },
        )
        return
    }
    val accent = LocalNostrVaultColors.current.primary
    Surface(
        shape = RoundedCornerShape(50),
        color = if (playingThis) accent else androidx.compose.ui.graphics.Color.Transparent,
        border = BorderStroke(1.dp, accent),
        modifier = modifier
            .clickable(role = Role.Button, onClick = onClick)
            .semantics { contentDescription = description },
    ) {
        Text(
            label, color = if (playingThis) com.nostrvault.ui.theme.OnAccent else accent, fontSize = 11.sp,
            fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp),
        )
    }
}
