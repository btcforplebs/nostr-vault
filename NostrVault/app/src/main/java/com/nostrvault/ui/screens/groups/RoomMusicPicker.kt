package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.groups.NowPlayingWire
import com.nostrvault.ui.screens.audio.artistName
import com.nostrvault.ui.screens.music.Artwork
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText

/**
 * Pick a song to play into the room: your own Nostr songs, then the audio files in your Vault. A pick starts it and
 * closes the sheet. Headphones sound best: the song you hear comes out of the speaker next to your microphone.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun RoomMusicPicker(viewModel: RoomMusicViewModel, onDismiss: () -> Unit) {
    val songs by viewModel.songs.collectAsState()
    val files by viewModel.files.collectAsState()
    val loading by viewModel.loading.collectAsState()
    val profiles by viewModel.profiles.collectAsState()
    LaunchedEffect(Unit) { viewModel.loadPicker() }
    ModalBottomSheet(onDismissRequest = onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        Column(Modifier.fillMaxWidth().padding(bottom = 24.dp)) {
            Text("Play music", color = PrimaryText, fontSize = 17.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(horizontal = 16.dp))
            Text(
                "Everyone hears it with your voice. Headphones sound best.",
                color = SecondaryText, fontSize = 12.sp, modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp),
            )
            if (loading && songs.isEmpty() && files.isEmpty()) {
                Box(Modifier.fillMaxWidth().padding(24.dp), contentAlignment = Alignment.Center) {
                    CircularProgressIndicator(Modifier.size(28.dp), strokeWidth = 2.dp)
                }
            } else if (songs.isEmpty() && files.isEmpty()) {
                Text(
                    "No songs yet. Post a song from the Music tab or put an audio file in your Vault.",
                    color = SecondaryText, fontSize = 14.sp, modifier = Modifier.padding(16.dp),
                )
            }
            LazyColumn(Modifier.fillMaxWidth().heightIn(max = 480.dp)) {
                if (songs.isNotEmpty()) item { Header("Your songs") }
                items(songs, key = { "s:" + it.address }) { song ->
                    val artist = artistName(song, profiles)
                    PickRow(song.title, artist, { Artwork(song.artworkUrl, 44.dp) }) {
                        if (viewModel.play(song, artist)) onDismiss()
                    }
                }
                if (files.isNotEmpty()) item { Header("Vault files") }
                items(files, key = { "f:" + it.sha256 }) { file ->
                    val title = NowPlayingWire.webTitle(file.localFile?.name ?: file.displayUrl)
                    val shown = if (title == "Song") "Audio file ${file.sha256.take(8)}" else title
                    PickRow(shown, if (file.isLocal) "On this device" else "In your Vault", {
                        Icon(NostrVaultIcons.Headphones, null, tint = LocalNostrVaultColors.current.primary, modifier = Modifier.size(44.dp).padding(8.dp))
                    }) {
                        if (viewModel.play(file)) onDismiss()
                    }
                }
            }
        }
    }
}

@Composable
private fun Header(text: String) {
    Text(text, color = SecondaryText, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(start = 16.dp, top = 12.dp, bottom = 4.dp))
}

@Composable
private fun PickRow(title: String, subtitle: String, art: @Composable () -> Unit, onClick: () -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.fillMaxWidth().clickable(role = Role.Button, onClick = onClick).padding(horizontal = 16.dp, vertical = 8.dp),
    ) {
        art()
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            Text(title, color = PrimaryText, fontSize = 15.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(subtitle, color = SecondaryText, fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}
