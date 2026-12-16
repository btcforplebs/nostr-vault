package com.nostrvault.ui.screens.groups

import android.Manifest
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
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
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.data.model.groups.NowPlayingWire
import com.nostrvault.relay.HavenQuoteDecoder
import com.nostrvault.service.groups.GroupVoiceService
import com.nostrvault.service.music.MusicPlayer
import com.nostrvault.service.music.PlayerTrack
import com.nostrvault.ui.screens.audio.NostrSongQuoteCard
import com.nostrvault.ui.theme.BorderStrong
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.TertiaryGroupedBg

/**
 * Room music under the talking faces (RESEARCH/NV_ROOM_MUSIC_2026_12_16.md, Narrowed scope). Playing yourself: the
 * song's name and Stop. Someone else playing: "▶ name · song" and the song card; a tap loads it in NV's player,
 * paused while the room is live (RoomAudioGuard). Nobody playing, and you may talk: Play music opens the picker.
 * Apple twin: RoomNowPlayingRow.swift; web: RoomMusic.jsx.
 */
@Composable
fun RoomMusicRow(inRoom: GroupVoiceService.State.InRoom, viewModel: RoomMusicViewModel = hiltViewModel()) {
    val mine = inRoom.music
    val other = NowPlayingWire.shown(inRoom.nowPlaying)
    var picking by remember { mutableStateOf(false) }
    val askMic = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted -> if (granted) picking = true }
    val pad = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp)
    when {
        mine != null -> Row(verticalAlignment = Alignment.CenterVertically, modifier = pad) {
            Text("♪", color = LocalNostrVaultColors.current.primary, fontSize = 16.sp)
            Spacer(Modifier.width(8.dp))
            Text(
                "You're playing · ${mine.title}", color = PrimaryText, fontSize = 14.sp, maxLines = 1,
                overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f),
            )
            TextButton(onClick = viewModel::stop) { Text("Stop", color = ErrorRed, fontWeight = FontWeight.SemiBold) }
        }
        other != null -> NowPlaying(other, inRoom, viewModel, pad)
        inRoom.canPublish -> OutlinedButton(
            onClick = { if (viewModel.voice.hasMic()) picking = true else askMic.launch(Manifest.permission.RECORD_AUDIO) },
            modifier = pad,
        ) {
            Text("♪", fontSize = 15.sp)
            Spacer(Modifier.size(6.dp))
            Text("Play music")
        }
    }
    if (picking) RoomMusicPicker(viewModel, onDismiss = { picking = false })
}

@Composable
private fun NowPlaying(entry: NowPlayingWire.Entry, inRoom: GroupVoiceService.State.InRoom, viewModel: RoomMusicViewModel, modifier: Modifier) {
    val profiles by viewModel.profiles.collectAsState()
    val resolved by viewModel.resolved.collectAsState()
    val link = NowPlayingWire.parse(entry.link, HavenQuoteDecoder)
    LaunchedEffect(entry.link) { viewModel.resolve(entry.link) }
    val name = viewModel.who(entry.pubkey, inRoom)
    Column(modifier) {
        val song = resolved[entry.link]
        val songName = when {
            song != null -> song.title
            link is NowPlayingWire.Link.Web -> NowPlayingWire.webTitle(link.url)
            else -> "a song"
        }
        Text(
            "▶ $name · $songName", color = SecondaryText, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis,
            modifier = Modifier.padding(bottom = 6.dp),
        )
        when {
            song != null -> NostrSongQuoteCard(song, profiles[song.pubkey])
            link is NowPlayingWire.Link.Web -> WebSongCard(link.url, songName, name)
        }
    }
}

/** A plain file someone plays: a tap loads it in NV's player (paused while the room is live). */
@Composable
private fun WebSongCard(url: String, title: String, who: String) {
    val track = PlayerTrack(id = url, title = title, artist = who, artworkUrl = null, audioUrl = url, durationSec = null)
    Surface(
        shape = RoundedCornerShape(8.dp),
        color = TertiaryGroupedBg,
        border = BorderStroke(1.dp, BorderStrong),
        modifier = Modifier
            .fillMaxWidth()
            .clickable(role = Role.Button) { MusicPlayer.playTracks(listOf(track), 0) }
            .semantics { contentDescription = "Song: $title. Open in the player" },
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(10.dp)) {
            Icon(NostrVaultIcons.Headphones, null, tint = LocalNostrVaultColors.current.primary, modifier = Modifier.size(28.dp))
            Spacer(Modifier.width(12.dp))
            Text(title, color = PrimaryText, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}
