package com.nostrvault.ui.screens.audio

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import com.nostrvault.data.podcast.PlayerPodcast
import com.nostrvault.data.podcast.PodcastFeedLoader
import com.nostrvault.data.podcast.PodcastSubscription
import com.nostrvault.ui.screens.music.MusicZapViewModel
import com.nostrvault.ui.screens.music.takesZaps
import com.nostrvault.ui.screens.podcasts.PodcastsViewModel

/**
 * The player's zap for an episode (Audio plan B8 follow-up): pays the podcaster the episode's feed names ("linked by
 * the feed", never verified), or a Nostr show's verified host (never the show key, Tron M1), and names the episode with NIP-73 `i`/`k`. Hidden until the
 * feed names someone whose profile takes zaps. iOS: Views/Audio/AudioEpisodeZapPill.swift.
 */
@Composable
fun AudioEpisodeZapPill(podcast: PlayerPodcast, zapModel: MusicZapViewModel) {
    val podcasts: PodcastsViewModel = androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel()
    val states by podcasts.feeds.states.collectAsState()
    val profiles by zapModel.profiles.collectAsState()
    val url = podcast.feedUrl
    // The feed names the podcaster; the player may open before it is loaded.
    LaunchedEffect(url) { if (url != null) podcasts.loadFeed(url) }
    val linkedNpub = url?.let { (states[PodcastSubscription.feedKey(it)] as? PodcastFeedLoader.State.Loaded)?.feed?.linkedNpub }
    val who = podcast.podcaster(linkedNpub, com.nostrvault.ui.screens.podcasts.verifiedHosts(podcast.show, podcasts)) ?: return
    LaunchedEffect(who.pubkey) { zapModel.loadProfile(who.pubkey) }
    if (!takesZaps(profiles[who.pubkey])) return
    AudioZapPill(
        hex = who.pubkey, name = profiles[who.pubkey]?.bestName?.takeIf { it.isNotBlank() } ?: "the podcaster",
        zapModel = zapModel, item = podcast.zapItem, linkedByFeed = who.linkedByFeed,
    )
}
