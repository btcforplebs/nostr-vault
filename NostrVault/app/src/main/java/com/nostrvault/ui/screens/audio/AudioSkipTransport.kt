package com.nostrvault.ui.screens.audio

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.FastForward
import androidx.compose.material.icons.filled.PauseCircle
import androidx.compose.material.icons.filled.PlayCircle
import androidx.compose.material.icons.filled.Replay
import androidx.compose.material.icons.filled.SkipNext
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.service.audio.AudioPlaybackRules
import com.nostrvault.service.music.MusicPlayer
import com.nostrvault.service.music.PlayerTrack
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText

/**
 * The full player's controls for an episode or a web page (Audio plan B2): speed (episodes), back 15 s, play /
 * pause, forward 30 s, and next when the queue has one. Songs keep shuffle / previous / next / repeat.
 * iOS: AudioSkipTransport.swift.
 */
@Composable
fun AudioSkipTransport(track: PlayerTrack) {
    val playing by MusicPlayer.isPlaying.collectAsState()
    val hasNext by MusicPlayer.hasNext.collectAsState()
    val rate by MusicPlayer.rate.collectAsState()
    val accent = LocalNostrVaultColors.current.primary
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceBetween, modifier = Modifier.fillMaxWidth()) {
        if (track.allowsSpeed) {
            val label = AudioPlaybackRules.speedLabel(rate)
            TextButton(
                onClick = MusicPlayer::cycleSpeed,
                modifier = Modifier
                    .background(accent.copy(alpha = if (rate == 1f) 0f else 0.18f), CircleShape)
                    .semantics { contentDescription = "Speed"; stateDescription = label },
            ) {
                Text(label, color = if (rate == 1f) SecondaryText else accent, fontSize = 15.sp, fontWeight = FontWeight.Bold)
            }
        } else {
            Text("", modifier = Modifier.padding(horizontal = 24.dp))
        }
        IconButton(onClick = { MusicPlayer.skipBy(-AudioPlaybackRules.SKIP_BACK_SECONDS) }, modifier = Modifier.size(56.dp)) {
            Icon(Icons.Filled.Replay, contentDescription = "Back 15 seconds", tint = PrimaryText, modifier = Modifier.size(32.dp))
        }
        IconButton(onClick = MusicPlayer::togglePlayPause, modifier = Modifier.size(72.dp)) {
            Icon(
                if (playing) Icons.Filled.PauseCircle else Icons.Filled.PlayCircle,
                contentDescription = if (playing) "Pause" else "Play",
                tint = accent, modifier = Modifier.size(68.dp),
            )
        }
        IconButton(onClick = { MusicPlayer.skipBy(AudioPlaybackRules.SKIP_FORWARD_SECONDS) }, modifier = Modifier.size(56.dp)) {
            Icon(Icons.Filled.FastForward, contentDescription = "Forward 30 seconds", tint = PrimaryText, modifier = Modifier.size(32.dp))
        }
        IconButton(onClick = MusicPlayer::next, enabled = hasNext, modifier = Modifier.size(48.dp)) {
            Icon(Icons.Filled.SkipNext, contentDescription = "Next", tint = if (hasNext) PrimaryText else SecondaryText)
        }
    }
}
