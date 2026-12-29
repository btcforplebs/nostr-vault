package com.nostrvault.ui.screens.audio

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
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
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.service.audio.NostrPlaylist
import com.nostrvault.service.audio.NostrTrack
import com.nostrvault.ui.screens.music.Artwork
import com.nostrvault.ui.screens.music.MusicActions
import com.nostrvault.ui.screens.music.MusicSectionTitle
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText

/**
 * "Playlists from your follows" (kind 34139, gruuv fit item 4), under their songs in the Music tab. A tap opens the
 * playlist in place: its songs in the playlist's order. Hidden while there are none. iOS: NostrPlaylistsSection.swift.
 */
@Composable
fun NostrPlaylistsSection(actions: MusicActions, songs: List<NostrTrack>, profiles: Map<String, FeedProfile>) {
    val model: NostrPlaylistsViewModel = androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel()
    val playlists by model.playlists.collectAsState()
    val extra by model.extra.collectAsState()
    val notFound by model.notFound.collectAsState()
    val blocked by actions.blockedPubkeys.collectAsState()
    var opened by rememberSaveable { mutableStateOf<String?>(null) }
    var showsAll by rememberSaveable { mutableStateOf(false) }
    val follows = actions.followedPubkeys()
    LaunchedEffect(follows.size, blocked) { model.load(follows, blocked) }
    if (playlists.isEmpty()) return
    val shown = if (showsAll) playlists else playlists.take(SHORT_COUNT)
    Column(Modifier.fillMaxWidth()) {
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
            Column(Modifier.weight(1f)) { MusicSectionTitle("Playlists from your follows") }
            if (playlists.size > SHORT_COUNT) TextButton(onClick = { showsAll = !showsAll }) {
                Text(if (showsAll) "Show less" else "Show all ${playlists.size}", color = LocalNostrVaultColors.current.primary,
                    fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
            }
        }
        for (list in shown) {
            val isOpen = opened == list.address
            val by = profiles[list.pubkey]?.let { it.displayName?.takeIf(String::isNotBlank) ?: it.name } ?: "Nostr"
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.fillMaxWidth()
                    .clickable(role = Role.Button) {
                        opened = if (isOpen) null else list.address
                        if (!isOpen) model.open(list, songs, blocked)
                    }
                    .padding(vertical = 6.dp)
                    .semantics { contentDescription = "Playlist ${list.title}, by $by, ${list.refs.size} songs" },
            ) {
                Artwork(list.imageUrl, 48.dp)
                Spacer(Modifier.width(12.dp))
                Column(Modifier.weight(1f)) {
                    Text(list.title, color = PrimaryText, fontSize = 15.sp, fontWeight = FontWeight.SemiBold,
                        maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text("${list.refs.size} songs · $by", color = SecondaryText, fontSize = 13.sp,
                        maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
            if (isOpen) {
                val tracks = NostrPlaylist.songs(list, songs + extra.values)
                Column(Modifier.padding(start = 16.dp)) {
                    if (tracks.isEmpty()) {
                        val missing = list.address in notFound
                        Text(
                            playlistEmptyLine(list.refs.isEmpty(), missing), color = SecondaryText, fontSize = 13.sp,
                            modifier = (if (missing) Modifier.clickable(role = Role.Button) { model.open(list, songs, blocked) } else Modifier)
                                .padding(vertical = 6.dp),
                        )
                    }
                    tracks.forEachIndexed { index, track -> NostrTrackRow(track, tracks, index, profiles, actions.onShare) }
                }
            }
        }
    }
}

/** What an opened playlist with no songs to show says. */
internal fun playlistEmptyLine(hasNoSongs: Boolean, notFound: Boolean): String = when {
    hasNoSongs -> "No songs in this playlist"
    notFound -> "Couldn't find its songs. Check your connection, then tap to try again."
    else -> "Looking for its songs…"
}

private const val SHORT_COUNT = 5
