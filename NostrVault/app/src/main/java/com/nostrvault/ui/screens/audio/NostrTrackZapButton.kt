package com.nostrvault.ui.screens.audio

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Bolt
import androidx.compose.material.icons.filled.FlashOff
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.audio.AudioCommentTarget
import com.nostrvault.data.audio.AudioZapItem
import com.nostrvault.service.audio.NostrTrack
import com.nostrvault.ui.screens.music.MusicZapViewModel
import com.nostrvault.ui.screens.music.takesZaps
import com.nostrvault.ui.theme.SecondaryText

/**
 * Zap a Nostr song from its row (Music tab check 2026-12-07, fix 9): the same zap as Now Playing's pill, paid to the
 * song's author and naming the song (`a`). An author whose profile has no lightning address gets a dimmed bolt that
 * says so when tapped, instead of nothing. Hidden until their profile loads. iOS: NostrTrackList row zap.
 */
@Composable
fun NostrTrackZapButton(track: NostrTrack, artist: String) {
    val zapModel: MusicZapViewModel = androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel()
    if (track.zapSplits.isNotEmpty()) {
        SongZapSplitPill(track.zapSplits, artist, zapModel, AudioCommentTarget.track(track.address)?.let(::AudioZapItem), compact = true)
        return
    }
    val profiles by zapModel.profiles.collectAsState()
    LaunchedEffect(track.pubkey) { zapModel.loadProfile(track.pubkey) }
    val profile = profiles[track.pubkey] ?: return
    if (takesZaps(profile)) {
        val target = AudioCommentTarget.track(track.address)
        AudioZapPill(hex = track.pubkey, name = artist, zapModel = zapModel, item = target?.let(::AudioZapItem), compact = true)
        return
    }
    var noteShown by remember { mutableStateOf(false) }
    val note = cantTakeZapsNote(artist)
    Box {
        IconButton(onClick = { noteShown = true }, modifier = Modifier.size(36.dp).semantics { contentDescription = note }) {
            Icon(Icons.Filled.FlashOff, contentDescription = null, tint = SecondaryText.copy(alpha = 0.6f), modifier = Modifier.size(18.dp))
        }
        DropdownMenu(expanded = noteShown, onDismissRequest = { noteShown = false }) {
            Text(note, color = SecondaryText, fontSize = 13.sp, modifier = Modifier.padding(horizontal = 14.dp, vertical = 8.dp))
        }
    }
}

/** The short line Now Playing and the split pill show, as Apple and web do; the full [cantTakeZapsNote] is its TalkBack text. */
const val CANT_TAKE_ZAPS_SHORT = "Can't take zaps"

/** What a song row and Now Playing say when the artist has no lightning address (lud16/lud06). */
fun cantTakeZapsNote(name: String): String = "${name.trim().ifEmpty { "This artist" }} can't take zaps yet: no lightning address on their profile."
