package com.nostrvault.data.podcast

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.relay.HavenBridge
import com.nostrvault.service.NostrService
import com.nostrvault.service.fetchRelayLists
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.withContext
import java.util.concurrent.ConcurrentHashMap
import javax.inject.Inject
import javax.inject.Singleton

/**
 * A Nostr show's own metadata and episodes, read from the user's read relays
 * and the show key's write relays. Used for a subscribed show discovery didn't
 * bring in, and to fill a show discovery found without episodes.
 * Apple twin: PodcastNostrShowLoader.swift.
 */
@Singleton
class PodcastNostrShowLoader @Inject constructor(
    private val nostrService: NostrService,
    private val configStore: ConfigStore,
    private val discovery: PodcastDiscovery,
) {
    private val _shows = MutableStateFlow<Map<String, DiscoveredNostrShow>>(emptyMap())
    val shows: StateFlow<Map<String, DiscoveredNostrShow>> = _shows.asStateFlow()
    private val _loading = MutableStateFlow<Set<String>>(emptySet())
    val loading: StateFlow<Set<String>> = _loading.asStateFlow()
    private val loadedAt = ConcurrentHashMap<String, Long>()

    /** Discovery's copy when it has episodes, else what was fetched here. */
    fun show(pubkey: String): DiscoveredNostrShow? {
        val key = pubkey.lowercase()
        discovery.result.value.shows.firstOrNull { it.pubkey == key && it.episodes.isNotEmpty() }?.let { return it }
        return _shows.value[key]
    }

    suspend fun load(pubkey: String, force: Boolean = false) {
        val key = pubkey.lowercase()
        if (key in _loading.value) return
        if (!force && System.currentTimeMillis() - (loadedAt[key] ?: 0) < PodcastFeedLoader.KEEP_FOR_MS) return
        _loading.update { it + key }
        try {
            nostrService.fetchRelayLists(listOf(key))
            val relays = (configStore.config.value.readRelays + nostrService.outboxRelays.value[key].orEmpty()).distinct()
            if (relays.isEmpty()) return
            val kinds = listOf(PodcastDiscoveryKind.NATIVE_SHOW, PodcastDiscoveryKind.NATIVE_EPISODE, PodcastDiscoveryKind.PODSTR_EPISODE)
            val filter = PodcastDiscovery.filter(kinds, authors = listOf(key), limit = 300)
            val events = withContext(Dispatchers.IO) {
                runCatching { nostrService.queryRawEvents(listOf(filter), relays, timeoutMs = 8_000L) }.getOrDefault(emptyList())
                    .mapNotNull { ev -> PodcastDiscovery.event(ev)?.takeIf { HavenBridge.verifyEvent(ev.toString()) } }
            }
            _shows.update { it + (key to PodcastNostrShowBuilder.show(key, events)) }
            loadedAt[key] = System.currentTimeMillis()
        } finally {
            _loading.update { it - key }
        }
    }
}
