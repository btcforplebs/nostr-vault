package com.nostrvault.ui.screens.podcasts

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.OpenInNew
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material3.Button
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.audio.AudioCommentTarget
import com.nostrvault.data.audio.AudioZapItem
import com.nostrvault.data.podcast.PodcastDiscoveryIndex
import com.nostrvault.data.podcast.PodcastFeedLoader
import com.nostrvault.data.podcast.PodcastShowRef
import com.nostrvault.data.podcast.PodcastSubscription
import com.nostrvault.data.podcast.PodcasterZap
import com.nostrvault.ui.screens.audio.AudioCommentsView
import com.nostrvault.data.podcast.PodcastEpisodeRef
import com.nostrvault.data.podcast.PodcastPlayback
import com.nostrvault.service.music.MusicPlayer
import com.nostrvault.ui.screens.music.Artwork
import com.nostrvault.ui.screens.music.MusicBackButton
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText

/**
 * One episode: cover, title, show, date and length, Play, the show notes, and
 * its web page when the feed gives one. Apple twin: PodcastEpisodePage.swift
 * with B7 comments and B8 zaps.
 */
@Composable
fun PodcastEpisodePage(episode: PodcastEpisodeRef, model: PodcastsViewModel, onBack: () -> Unit) {
    val path by PodcastsTabState.path.collectAsState()
    val current by MusicPlayer.current.collectAsState()
    val isPlaying by MusicPlayer.isPlaying.collectAsState()
    val uri = LocalUriHandler.current
    val isCurrent = current?.id == episode.playerId
    val playing = isCurrent && isPlaying
    val states by model.feeds.states.collectAsState()
    val feedUrl = (episode.show as? PodcastShowRef.Feed)?.url
    // The feed names the podcaster; the page may open before it is loaded.
    LaunchedEffect(feedUrl) { if (feedUrl != null) model.loadFeed(feedUrl) }
    val linkedNpub = feedUrl?.let { (states[PodcastSubscription.feedKey(it)] as? PodcastFeedLoader.State.Loaded)?.feed?.linkedNpub }
    Column(verticalArrangement = Arrangement.spacedBy(16.dp)) {
        MusicBackButton(onBack)
        Row(horizontalArrangement = Arrangement.spacedBy(14.dp)) {
            Artwork(episode.artworkUrl, 110.dp, RoundedCornerShape(12.dp))
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(episode.title, color = PrimaryText, fontSize = 19.sp, fontWeight = FontWeight.Bold, maxLines = 4, modifier = Modifier.semantics { heading() })
                Text(
                    episode.showTitle, color = LocalNostrVaultColors.current.primary, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, maxLines = 2,
                    modifier = Modifier.clickable {
                        // Back to the show when it opened this page, else its page.
                        val opener = path.dropLast(1).lastOrNull()
                        if (opener == PodcastsPage.Show(episode.show)) onBack() else PodcastsTabState.open(PodcastsPage.Show(episode.show))
                    },
                )
                Text(PodcastFormat.line(episode.published, episode.duration), color = SecondaryText, fontSize = 12.sp)
            }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Button(onClick = { PodcastPlayback.toggle(episode) }) {
                Icon(if (playing) Icons.Filled.Pause else Icons.Filled.PlayArrow, contentDescription = null, modifier = Modifier.size(18.dp))
                Text(if (playing) " Pause" else if (isCurrent) " Resume" else " Play")
            }
            episode.link?.let(PodcastDiscoveryIndex::httpUrl)?.let { link ->
                OutlinedButton(onClick = { runCatching { uri.openUri(link) } }) {
                    Icon(Icons.AutoMirrored.Filled.OpenInNew, contentDescription = null, modifier = Modifier.size(16.dp))
                    Text(" Episode page")
                }
            }
        }
        // A Nostr show pays its verified host, never the show key (Tron M1).
        PodcasterZap.podcaster(episode.show, linkedNpub, verifiedHosts(episode.show, model))?.let { who ->
            PodcasterZapRow(who, AudioZapItem(episode.podcastId?.let { AudioCommentTarget.Podcast(it, episode.link) }))
        }
        episode.summary?.takeIf { it.isNotEmpty() }?.let { SelectionContainer { Text(it, color = PrimaryText, fontSize = 14.sp) } }
        episode.podcastId?.let { id ->
            HorizontalDivider()
            AudioCommentsView(AudioCommentTarget.Podcast(id, episode.link))
        }
    }
}
