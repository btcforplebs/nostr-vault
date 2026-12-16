package com.nostrvault.ui.screens.audio

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.GraphicEq
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.service.audio.AudioSource
import com.nostrvault.service.audio.NostrTrack
import com.nostrvault.service.music.MusicPlayer
import com.nostrvault.service.music.PlayerTrack
import com.nostrvault.ui.screens.music.Artwork
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText

/** The player id of a Nostr song. */
fun nostrPlayerId(track: NostrTrack) = "nostr:" + track.address

/** A Nostr song in the player: its address is its id and source. iOS: PlayerTrack(_ track: NostrTrack). */
fun NostrTrack.toPlayerTrack(artistName: String?): PlayerTrack = also { com.nostrvault.service.audio.SongZapSplits.remember(it) }.toPlayerTrackOnly(artistName)

private fun NostrTrack.toPlayerTrackOnly(artistName: String?) = PlayerTrack(
    id = nostrPlayerId(this), title = title, artist = artist ?: artistName ?: "Nostr", artworkUrl = artworkUrl,
    audioUrl = audioUrl, durationSec = duration, albumTitle = album, pageUrl = pageUrl,
    source = AudioSource.NostrTrack(address),
)

/** The song's own artist tag, else the poster's name. */
fun artistName(track: NostrTrack, profiles: Map<String, FeedProfile>): String =
    track.artist ?: profiles[track.pubkey]?.let { it.displayName?.takeIf(String::isNotBlank) ?: it.name?.takeIf(String::isNotBlank) } ?: "Nostr"

/**
 * One Nostr song row (Audio plan B3). Tap plays from that song on (or pauses the one playing). A paywalled Wavlake
 * song plays its preview and says so. iOS: NostrTrackList.swift.
 */
@Composable
fun NostrTrackRow(
    track: NostrTrack,
    list: List<NostrTrack>,
    index: Int,
    profiles: Map<String, FeedProfile>,
    /** Opens compose with this text ("Post about this"); null leaves that item out of the Share menu. */
    onPostAbout: ((String) -> Unit)? = null,
    /** An album's track number: shown in place of the artwork, as on Apple (NostrTrackRow number) and web. */
    number: Int? = null,
) {
    val current by MusicPlayer.current.collectAsState()
    val playing by MusicPlayer.isPlaying.collectAsState()
    val isCurrent = current?.id == nostrPlayerId(track)
    val artist = artistName(track, profiles)
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .clickable(role = Role.Button, onClickLabel = if (isCurrent && playing) "Pause" else "Play") {
                if (isCurrent) MusicPlayer.togglePlayPause()
                else MusicPlayer.playTracks(list.map { it.toPlayerTrack(artistName(it, profiles)) }, index)
            }
            .padding(vertical = 6.dp)
            .semantics {
                contentDescription = (number?.let { "Track $it, " } ?: "") + "${track.title}, $artist"
                if (isCurrent) stateDescription = if (playing) "Playing" else "Paused"
            },
    ) {
        if (number != null) {
            Box(contentAlignment = Alignment.Center, modifier = Modifier.width(28.dp).height(40.dp)) {
                if (isCurrent) Icon(
                    if (playing) Icons.Filled.GraphicEq else Icons.Filled.Pause, contentDescription = null,
                    tint = LocalNostrVaultColors.current.primary, modifier = Modifier.size(16.dp),
                ) else Text("$number", color = SecondaryText, fontSize = 15.sp, fontWeight = FontWeight.Medium)
            }
        } else Box(contentAlignment = Alignment.Center) {
            Artwork(track.artworkUrl, 48.dp)
            if (isCurrent) Icon(
                if (playing) Icons.Filled.GraphicEq else Icons.Filled.Pause, contentDescription = null,
                tint = Color.White, modifier = Modifier.size(18.dp),
            )
        }
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            Text(
                track.title, color = if (isCurrent) LocalNostrVaultColors.current.primary else PrimaryText,
                fontSize = 15.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis,
            )
            Row(verticalAlignment = Alignment.CenterVertically) {
                if (track.isPreview) {
                    Text(
                        "Preview", color = SecondaryText, fontSize = 10.sp, fontWeight = FontWeight.Bold,
                        modifier = Modifier.background(SecondaryText.copy(alpha = 0.2f), RoundedCornerShape(50)).padding(horizontal = 5.dp, vertical = 1.dp),
                    )
                    Spacer(Modifier.width(5.dp))
                }
                Text(artist, color = SecondaryText, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        track.duration?.let { secs ->
            Text(com.nostrvault.ui.components.VideoPlayerControls.clock(secs * 1000L), color = SecondaryText, fontSize = 12.sp)
        }
        Spacer(Modifier.width(6.dp))
        // In a voice room: play this song into the room (room music step 2); a normal tap is unchanged.
        com.nostrvault.ui.screens.groups.PlayInRoomButton({ com.nostrvault.ui.screens.groups.RoomMusicChoices.nostr(track, artist) })
        NostrTrackZapButton(track, artist)
        NostrSongMenu(track.address, track.title, artist, onPostAbout)
    }
}
