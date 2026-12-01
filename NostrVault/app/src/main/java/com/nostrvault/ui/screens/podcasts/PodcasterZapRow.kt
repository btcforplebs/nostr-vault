package com.nostrvault.ui.screens.podcasts

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Link
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.audio.AudioZapItem
import com.nostrvault.data.podcast.PlayerPodcaster
import com.nostrvault.relay.HavenBridge
import com.nostrvault.ui.screens.audio.AudioZapPill
import com.nostrvault.ui.screens.music.MusicZapViewModel
import com.nostrvault.ui.screens.music.takesZaps
import com.nostrvault.ui.theme.SecondaryText

/**
 * "Podcaster on Nostr" with a Zap pill (Audio plan B8). For an RSS show the npub is one the feed names: anyone can
 * put any npub in their own feed, so it reads "linked by the feed" and is never shown as verified (design §2). For a
 * Nostr show the show's own key signs its episodes, so it is the show. The zap names the show or episode with NIP-73
 * `i`/`k`. Apple twin: Views/Podcasts/PodcasterZapRow.swift.
 */
@Composable
fun PodcasterZapRow(podcaster: PlayerPodcaster, item: AudioZapItem) {
    val zapModel: MusicZapViewModel = androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel()
    val profiles by zapModel.profiles.collectAsState()
    LaunchedEffect(podcaster.pubkey) { zapModel.loadProfile(podcaster.pubkey) }
    val caption = if (podcaster.linkedByFeed) {
        "Podcaster on Nostr, linked by the feed: ${HavenBridge.encodeNpub(podcaster.pubkey)?.take(12).orEmpty()}…"
    } else {
        "This show is on Nostr"
    }
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Icon(Icons.Filled.Link, contentDescription = null, tint = SecondaryText, modifier = Modifier.size(16.dp))
        Text(caption, color = SecondaryText, fontSize = 12.sp, maxLines = 2, modifier = Modifier.weight(1f))
        if (takesZaps(profiles[podcaster.pubkey])) {
            AudioZapPill(
                hex = podcaster.pubkey,
                name = profiles[podcaster.pubkey]?.bestName?.takeIf { it.isNotBlank() } ?: "the podcaster",
                zapModel = zapModel, item = item, linkedByFeed = podcaster.linkedByFeed,
            )
        }
    }
}
