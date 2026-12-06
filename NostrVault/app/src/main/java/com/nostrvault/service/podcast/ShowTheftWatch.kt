package com.nostrvault.service.podcast

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.podcast.PodcastDiscovery
import com.nostrvault.data.podcast.ShowSigner
import com.nostrvault.data.podcast.ShowTheftAlarm
import com.nostrvault.relay.HavenBridge
import com.nostrvault.service.NostrService
import com.nostrvault.service.fetchRelayLists
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import javax.inject.Inject
import javax.inject.Singleton

/**
 * Looks for events a show key signed that none of this account's devices did (Tron S4). Reads the show's
 * 0/54/10002/10154 from the read relays and the show's write relays, and checks them against the publish log (this
 * phone's, merged with the other devices' through the backup). Read-only. Apple twin `ShowTheftWatch.swift`.
 */
@Singleton
class ShowTheftWatch @Inject constructor(
    private val nostrService: NostrService,
    private val configStore: ConfigStore,
    private val showSigner: ShowSigner,
) {
    private val _suspects = MutableStateFlow<Map<String, List<ShowTheftAlarm.Seen>>>(emptyMap())
    /** Suspect events per show. */
    val suspects: StateFlow<Map<String, List<ShowTheftAlarm.Seen>>> = _suspects.asStateFlow()

    suspend fun check(show: String) {
        val s = show.lowercase()
        val since = showSigner.state.ownedSince(s) ?: return
        runCatching { nostrService.fetchRelayLists(listOf(s)) }
        val relays = (configStore.config.value.readRelays + nostrService.outboxRelays.value[s].orEmpty()).distinct()
        if (relays.isEmpty()) return
        val kinds = ShowTheftAlarm.WATCHED_KINDS.sorted()
        val filter = PodcastDiscovery.filter(kinds, authors = listOf(s), limit = 200).dropLast(1) + ",\"since\":$since}"
        val raw = runCatching { nostrService.queryRawEvents(listOf(filter), relays, timeoutMs = 8_000) }.getOrNull() ?: return
        val seen = raw.filter { HavenBridge.verifyEvent(it.toString()) }.mapNotNull(PodcastDiscovery::event)
            .map { ShowTheftAlarm.Seen(it.id, it.pubkey, it.kind, it.createdAt) }
        val found = ShowTheftAlarm.suspects(seen, s, showSigner.state.log(s).set, since)
        _suspects.update { it + (s to found) }
    }
}
