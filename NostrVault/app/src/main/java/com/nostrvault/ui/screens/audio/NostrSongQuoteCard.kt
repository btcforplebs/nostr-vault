package com.nostrvault.ui.screens.audio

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
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.service.audio.NostrTrack
import com.nostrvault.service.music.MusicPlayer
import com.nostrvault.ui.screens.music.Artwork
import com.nostrvault.ui.theme.BorderStrong
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.TertiaryGroupedBg

/** The song a quoted note is (kind 36787 / 31337), or null for anything else. */
fun nostrSongOf(note: FeedNote): NostrTrack? =
    if (note.kind !in NostrTrack.KINDS) null
    else NostrTrack.parse(note.kind, note.id, note.pubkey, note.createdAt.time / 1000, note.tags)

/**
 * A quoted song (`nostr:naddr1…` of a 36787 / 31337) as something to play, not its lyrics text (Music tab check
 * 2026-12-07, fix 5): art, title, artist and a play button. A tap anywhere plays it (or pauses it when it is the one
 * playing). iOS: QuotedNoteView song card.
 */
@Composable
fun NostrSongQuoteCard(track: NostrTrack, profile: FeedProfile?, modifier: Modifier = Modifier) {
    val current by MusicPlayer.current.collectAsState()
    val playing by MusicPlayer.isPlaying.collectAsState()
    val isCurrent = current?.id == nostrPlayerId(track)
    val artist = track.artist ?: profile?.bestName ?: "Nostr"
    val play = {
        if (isCurrent) MusicPlayer.togglePlayPause() else MusicPlayer.playTracks(listOf(track.toPlayerTrack(artist)), 0)
    }
    Surface(
        shape = RoundedCornerShape(8.dp),
        color = TertiaryGroupedBg,
        border = BorderStroke(1.dp, BorderStrong),
        modifier = modifier
            .fillMaxWidth()
            .clickable(role = Role.Button, onClick = play)
            .semantics { contentDescription = "Song: ${track.title}, $artist" },
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(10.dp)) {
            Artwork(track.artworkUrl, 56.dp)
            Spacer(Modifier.width(12.dp))
            Column(Modifier.weight(1f)) {
                Text(track.title, color = PrimaryText, fontSize = 15.sp, fontWeight = FontWeight.SemiBold,
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(artist, color = SecondaryText, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                track.album?.let {
                    Text(it, color = SecondaryText.copy(alpha = 0.8f), fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
            IconButton(onClick = play) {
                Icon(
                    if (isCurrent && playing) Icons.Filled.Pause else Icons.Filled.PlayArrow,
                    contentDescription = if (isCurrent && playing) "Pause" else "Play",
                    tint = LocalNostrVaultColors.current.primary, modifier = Modifier.size(30.dp),
                )
            }
        }
    }
}
