package com.nostrvault.ui.screens.podcasts

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import com.nostrvault.data.podcast.PodcastShowRef

/**
 * A Nostr show's verified hosts (their own 10064/10164 lists it), loading the show when it isn't held yet; empty for
 * an RSS show. Zaps and streaming sats pay these, never the show key (Tron M1, F4). Apple reads
 * `PodcastNostrShowLoader.shared.show(key)?.hosts` in place.
 */
@Composable
fun verifiedHosts(show: PodcastShowRef, model: PodcastsViewModel): List<String> {
    val key = (show as? PodcastShowRef.Nostr)?.pubkey ?: return emptyList()
    // Either source can bring the show in; reading both recomposes when one does.
    val fetched by model.nostrShows.shows.collectAsState()
    val found by model.discovery.result.collectAsState()
    LaunchedEffect(key) { if (model.nostrShows.show(key) == null) model.loadShow(key) }
    return remember(key, fetched, found) { model.nostrShows.show(key)?.hosts.orEmpty() }
}
