package com.nostrvault.ui.screens.podcasts

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.podcast.PodcastDiscovery
import com.nostrvault.data.podcast.PodcastFeedLoader
import com.nostrvault.data.podcast.PodcastNostrShowLoader
import com.nostrvault.data.podcast.PodcastSubscriptionStore
import com.nostrvault.data.podcast.podcastGate
import com.nostrvault.service.FeedService
import com.nostrvault.service.NostrService
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import javax.inject.Inject

/** The Podcasts tab's handle on the podcast services (B5 discovery, feeds, Nostr shows, subscriptions). */
@HiltViewModel
class PodcastsViewModel @Inject constructor(
    val discovery: PodcastDiscovery,
    val feeds: PodcastFeedLoader,
    val nostrShows: PodcastNostrShowLoader,
    val store: PodcastSubscriptionStore,
    private val nostrService: NostrService,
    private val feedService: FeedService,
    configStore: ConfigStore,
) : ViewModel() {
    val profiles: StateFlow<Map<String, FeedProfile>> = nostrService.profiles
    val activeAccount: StateFlow<String> = configStore.activeAccountHexPubkey

    fun refreshStore() { viewModelScope.launch { store.refresh() } }
    /** [publicOnly] for a feed someone else picked (a follow's shelf): see [PodcastFeedLoader.load]. */
    fun loadFeed(url: String, force: Boolean = false, publicOnly: Boolean = false) {
        viewModelScope.launch { feeds.load(url, force, publicOnly) }
    }
    fun loadShow(pubkey: String, force: Boolean = false) { viewModelScope.launch { nostrShows.load(pubkey, force) } }

    /** Who "Podcasters to follow" leaves out: you, your follows and your blocks, as discovery judges them. */
    fun peopleSkip(): PodcastsPeopleSkip = PodcastsPeopleSkip(
        me = nostrService.activeHexPubkey.ifEmpty { null },
        follows = feedService.followedPubkeys.value.mapTo(HashSet()) { it.lowercase() },
        blocked = feedService.podcastGate().blocked,
    )

    fun loadProfiles(pubkeys: Collection<String>) {
        val missing = pubkeys.filter { it !in profiles.value }.distinct()
        if (missing.isNotEmpty()) nostrService.fetchMissingProfiles(missing)
    }
}
