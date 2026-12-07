package com.nostrvault.ui.screens.audio

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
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
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.screens.music.MusicActions
import com.nostrvault.ui.screens.music.MusicSectionTitle
import com.nostrvault.ui.theme.LocalNostrVaultColors

/**
 * "From your follows" at the top of the Music tab (Audio plan B3): songs the people you follow posted on Nostr.
 * The newest few, with the rest a tap away; hidden while there are none. "Listening now" (30315) sits above, their playlists (34139) below. iOS: NostrMusicSection.swift.
 */
@Composable
fun NostrMusicSection(actions: MusicActions, wavlakeIds: Set<String>) {
    val model: NostrMusicViewModel = androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel()
    val tracks by model.tracks.collectAsState()
    val profiles by model.profiles.collectAsState()
    val blocked by actions.blockedPubkeys.collectAsState()
    var showsAll by rememberSaveable { mutableStateOf(false) }
    val follows = actions.followedPubkeys()
    LaunchedEffect(follows.size, blocked, wavlakeIds) { model.load(follows, blocked, wavlakeIds) }
    LaunchedEffect(tracks) { model.loadProfiles(tracks.filter { it.artist == null }.map { it.pubkey }.distinct()) }
    Column(Modifier.fillMaxWidth()) {
        NostrNowPlayingRow(actions)
        if (tracks.isNotEmpty()) FollowsSongs(tracks, profiles, showsAll, actions.onShare) { showsAll = it }
        NostrPlaylistsSection(actions, tracks, profiles)
    }
}

@Composable
private fun FollowsSongs(
    tracks: List<com.nostrvault.service.audio.NostrTrack>,
    profiles: Map<String, com.nostrvault.data.model.FeedProfile>,
    showsAll: Boolean,
    onPostAbout: (String) -> Unit,
    setShowsAll: (Boolean) -> Unit,
) {
    val shown = if (showsAll) tracks else tracks.take(SHORT_COUNT)
    Column(Modifier.fillMaxWidth()) {
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
            Column(Modifier.weight(1f)) { MusicSectionTitle("From your follows") }
            if (tracks.size > SHORT_COUNT) TextButton(onClick = { setShowsAll(!showsAll) }) {
                Text(if (showsAll) "Show less" else "Show all ${tracks.size}", color = LocalNostrVaultColors.current.primary,
                    fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
            }
        }
        shown.forEachIndexed { index, track -> NostrTrackRow(track, shown, index, profiles, onPostAbout) }
        Spacer(Modifier)
    }
}

private const val SHORT_COUNT = 8
