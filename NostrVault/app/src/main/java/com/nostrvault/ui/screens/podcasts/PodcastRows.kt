package com.nostrvault.ui.screens.podcasts

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.podcast.PodcastDiscoveryPeople
import com.nostrvault.data.podcast.PodcastEpisodeRef
import com.nostrvault.data.podcast.PodcastPlayback
import com.nostrvault.service.music.MusicPlayer
import com.nostrvault.ui.screens.music.Artwork
import com.nostrvault.ui.theme.Ink
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import java.net.URI
import java.text.DateFormat
import java.util.Date

/** A show to open: cover, title, one line under it. Apple twin: PodcastShowRow. */
@Composable
fun PodcastShowRow(title: String, subtitle: String, art: String?, badge: String? = null, onClick: () -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        modifier = Modifier.fillMaxWidth().clickable(role = Role.Button, onClick = onClick).padding(vertical = 4.dp),
    ) {
        Artwork(art, 56.dp)
        Column(Modifier.weight(1f)) {
            Text(title, color = PrimaryText, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis)
            Row(verticalAlignment = Alignment.CenterVertically) {
                if (badge != null) {
                    Text(
                        badge, color = SecondaryText, fontSize = 10.sp, fontWeight = FontWeight.Bold,
                        modifier = Modifier.background(Ink.copy(alpha = 0.1f), RoundedCornerShape(50)).padding(horizontal = 5.dp, vertical = 1.dp),
                    )
                    Spacer(Modifier.width(5.dp))
                }
                Text(subtitle, color = SecondaryText, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null, tint = SecondaryText)
    }
}

/** An episode in a list: tap the row to open it, the button to play it. Apple twin: PodcastEpisodeRow. */
@Composable
fun PodcastEpisodeRow(episode: PodcastEpisodeRef, onOpen: () -> Unit) {
    val current by MusicPlayer.current.collectAsState()
    val isCurrent = current?.id == episode.playerId
    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth().padding(vertical = 6.dp)) {
        Column(Modifier.weight(1f).clickable(role = Role.Button, onClickLabel = "Open the episode", onClick = onOpen)) {
            Text(
                episode.title, color = if (isCurrent) LocalNostrVaultColors.current.primary else PrimaryText,
                fontSize = 15.sp, fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis,
            )
            Text(PodcastFormat.line(episode.published, episode.duration), color = SecondaryText, fontSize = 12.sp)
        }
        PodcastPlayButton(episode)
    }
}

/** Play, or pause / resume when this episode is the one loaded. Apple twin: PodcastPlayButton. */
@Composable
fun PodcastPlayButton(episode: PodcastEpisodeRef) {
    val current by MusicPlayer.current.collectAsState()
    val isPlaying by MusicPlayer.isPlaying.collectAsState()
    val playing = current?.id == episode.playerId && isPlaying
    IconButton(onClick = { PodcastPlayback.toggle(episode) }) {
        Icon(
            if (playing) Icons.Filled.Pause else Icons.Filled.PlayArrow,
            contentDescription = if (playing) "Pause" else "Play",
            tint = LocalNostrVaultColors.current.primary, modifier = Modifier.size(28.dp),
        )
    }
}

/** "Listed by Alice and 3 others" for a discovery row. Apple twin: PodcastPeopleLine. */
object PodcastPeopleLine {
    fun text(people: PodcastDiscoveryPeople, verb: String, profiles: Map<String, FeedProfile>): String {
        val first = people.pubkeys.firstOrNull() ?: return ""
        val name = profiles[first]?.bestName?.takeIf { it.isNotBlank() } ?: "someone"
        val others = people.count - 1
        if (others <= 0) return "$verb by $name"
        return "$verb by $name and $others other${if (others == 1) "" else "s"}"
    }

    /** A shelf tile's subtitle: "Alice" or "Alice and 33 others". */
    fun who(people: PodcastDiscoveryPeople, profiles: Map<String, FeedProfile>): String {
        val first = people.pubkeys.firstOrNull() ?: return ""
        val name = profiles[first]?.bestName?.takeIf { it.isNotBlank() } ?: "Someone"
        val others = people.count - 1
        return if (others <= 0) name else "$name and $others other${if (others == 1) "" else "s"}"
    }
}

/** Dates, lengths and hosts as the tab writes them. Apple twin: PodcastFormat. */
object PodcastFormat {
    fun line(published: Long?, duration: Int?): String {
        val parts = mutableListOf<String>()
        if (published != null) parts += DateFormat.getDateInstance(DateFormat.MEDIUM).format(Date(published * 1000))
        if (duration != null && duration > 0) parts += length(duration)
        return parts.joinToString(" · ")
    }

    /** "1 h 4 min", "38 min", "45 s". */
    fun length(seconds: Int): String {
        val h = seconds / 3600
        val m = (seconds % 3600) / 60
        if (h > 0) return if (m > 0) "$h h $m min" else "$h h"
        if (m > 0) return "$m min"
        return "$seconds s"
    }

    fun host(url: String): String = runCatching { URI(url).host }.getOrNull()?.takeIf { it.isNotEmpty() } ?: url
}
