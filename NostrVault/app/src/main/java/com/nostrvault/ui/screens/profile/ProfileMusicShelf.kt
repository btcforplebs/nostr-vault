package com.nostrvault.ui.screens.profile

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.screens.audio.NostrTrackRow
import com.nostrvault.ui.screens.music.CollectionTile
import com.nostrvault.ui.screens.music.MusicSectionTitle
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.PrimaryText

/**
 * The top of a profile's Music tab (Logen 2026-12-06, RESEARCH NV_PROFILE_MUSIC §4 B): their albums or playlists
 * ([ProfileAlbums]) as a row of covers. Pressing a cover opens its songs in the album's own order under the row;
 * pressing a song plays the album from there. Nothing while they have none.
 * Web: ProfileMusic.jsx. iOS: ProfileMusicShelf.swift.
 */
fun LazyListScope.profileMusicShelf(shelf: ProfileAlbums.Shelf, onPostAbout: ((String) -> Unit)?) {
    if (shelf.albums.isEmpty()) return
    item(key = "profile-albums") { ProfileMusicShelf(shelf, onPostAbout) }
}

@Composable
private fun ProfileMusicShelf(shelf: ProfileAlbums.Shelf, onPostAbout: ((String) -> Unit)?) {
    var open by rememberSaveable { mutableStateOf<String?>(null) }
    val album = shelf.albums.firstOrNull { it.list.address == open }
    Column(Modifier.fillMaxWidth()) {
        Box(Modifier.padding(horizontal = 16.dp)) { MusicSectionTitle(shelf.label) }
        LazyRow(contentPadding = PaddingValues(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            items(shelf.albums, key = { it.list.address }) { a ->
                CollectionTile(a.list.title, ProfileAlbums.songCount(a.tracks.size), a.list.imageUrl,
                    RoundedCornerShape(10.dp), size = 130.dp) {
                    open = if (open == a.list.address) null else a.list.address
                }
            }
        }
        if (album != null) {
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth().padding(start = 16.dp, top = 8.dp)) {
                Text(album.list.title, color = PrimaryText, fontSize = 17.sp, fontWeight = FontWeight.Bold,
                    maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                TextButton(onClick = { open = null }) { Text("Close", color = LocalNostrVaultColors.current.primary, fontSize = 13.sp) }
            }
            album.tracks.forEachIndexed { index, track ->
                Box(Modifier.padding(horizontal = 16.dp)) {
                    NostrTrackRow(track, album.tracks, index, profiles = emptyMap(), onPostAbout = onPostAbout,
                        number = if (album.isAlbum) album.numbers.getOrNull(index) else null)
                }
            }
        }
    }
}
