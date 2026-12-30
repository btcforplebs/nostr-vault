package com.nostrvault.ui.screens.groups

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.groups.GroupList10009
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.groups.RelayFeed
import com.nostrvault.data.remote.WebSocketClient
import com.nostrvault.service.FeedService
import com.nostrvault.service.LiveFeedService
import com.nostrvault.service.NostrService
import com.nostrvault.service.groups.GroupService
import com.nostrvault.service.groups.RelayFeedVisit
import com.nostrvault.service.groups.RelayPageReader
import com.nostrvault.service.groups.RelayPageStore
import com.nostrvault.ui.navigation.GroupsFeedVisit
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.StateFlow
import javax.inject.Inject

/** A group relay's page (GroupRelayScreen): your groups there, and what the relay itself says ([RelayPageReader]). */
@HiltViewModel
class GroupRelayViewModel @Inject constructor(
    private val groups: GroupService,
    private val nostrService: NostrService,
    private val feedService: FeedService,
    private val liveFeed: LiveFeedService,
    private val visits: RelayFeedVisit,
) : ViewModel() {
    val entries: StateFlow<List<GroupList10009.Entry>> = groups.entries
    val states: StateFlow<Map<GroupRef, GroupService.GroupState>> = groups.states
    val profiles: StateFlow<Map<String, FeedProfile>> = nostrService.profiles
    val pages: StateFlow<Map<String, RelayPageStore.Entry>> = groups.relayPages.entries

    private var reader: RelayPageReader? = null

    /** The one relay this screen reads. Nothing is asked before [RelayPageReader.start]. */
    internal fun reader(relayUrl: String): RelayPageReader = reader ?: RelayPageReader(
        relayUrl = relayUrl,
        scope = viewModelScope,
        main = Dispatchers.Main.immediate,
        parse = Dispatchers.IO,
        store = groups.relayPages,
        // answersAuth off: this relay isn't told who is looking.
        connect = { WebSocketClient(it, CoroutineScope(SupervisorJob() + Dispatchers.IO), answersAuth = false) },
        verify = groups.verify,
        knownStreams = { liveFeed.streams.value },
        blocked = { feedService.blockedHexForActiveAccount() },
    ).also { reader = it }

    fun start() = groups.start()
    fun fetchProfiles(pubkeys: List<String>) = nostrService.fetchMissingProfiles(pubkeys)
    fun nameOf(pubkey: String, profiles: Map<String, FeedProfile>): String =
        if (pubkey == groups.account) "You" else profiles[pubkey]?.bestName ?: (pubkey.take(8) + "…")

    /**
     * Shows [feed] in the Feed tab: in the Groups feed on a relay of yours, else
     * in the Relays feed. True when the screen should open the tab: the Groups
     * feed opens it itself, and false is also a feed that can't be read there.
     */
    fun open(feed: RelayFeed, relayUrl: String, relayName: String): Boolean {
        if (entries.value.any { it.ref.relayUrl == relayUrl }) {
            GroupsFeedVisit.open(relayUrl, feed)
            return false
        }
        return visits.open(feed.address(relayUrl), "${feed.title} · $relayName")
    }

    override fun onCleared() { reader?.stop() }
}
