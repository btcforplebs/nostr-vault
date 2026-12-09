package com.nostrvault.ui.screens.audio

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.muteRulesForActiveAccount
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.relay.HavenBridge
import com.nostrvault.service.NostrService
import com.nostrvault.service.fetchRelayLists
import com.nostrvault.service.audio.NostrMusicFetch
import com.nostrvault.service.audio.NostrMusicRelayPlan
import com.nostrvault.service.audio.NostrTrack
import com.nostrvault.service.audio.PublishedSongs
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.longOrNull
import javax.inject.Inject

/**
 * Songs your follows posted on Nostr (Audio plan B3): kinds 36787 and 31337, read from each author's own relays
 * ([NostrMusicRelayPlan]), for follows you have not blocked, minus songs your mute list hides. No per-author cap (Logen 2026-12-01); each ask pages back ([NostrMusicFetch]). Songs Wavlake's
 * own catalog already shows are dropped by track id. iOS: Services/Audio/NostrMusicSource.swift.
 */
@HiltViewModel
class NostrMusicViewModel @Inject constructor(
    private val nostrService: NostrService,
    private val configStore: ConfigStore,
) : ViewModel() {
    private val _tracks = MutableStateFlow<List<NostrTrack>>(emptyList())
    val tracks: StateFlow<List<NostrTrack>> = _tracks.asStateFlow()
    val profiles: StateFlow<Map<String, FeedProfile>> = nostrService.profiles

    private var received: List<NostrTrack> = emptyList()
    private var loadedKey: String? = null
    private var loadedAt = 0L
    private var lastBlocked: Set<String> = emptySet()
    private var lastWavlakeIds: Set<String> = emptySet()

    init {
        // A song published on this device shows at once, and the next load asks the relays again.
        viewModelScope.launch {
            PublishedSongs.songs.collect { mine ->
                if (mine.isEmpty()) return@collect
                loadedAt = 0L
                publish(lastBlocked, lastWavlakeIds)
            }
        }
    }

    /** Loads (or reuses for 10 min) the songs of [follows] minus [blocked]; [wavlakeIds] are already shown. */
    fun load(follows: Set<String>, blocked: Set<String>, wavlakeIds: Set<String>) {
        val authors = follows.filter { it.lowercase() !in blocked.map(String::lowercase) }
        val key = authors.sorted().hashCode().toString()
        val now = System.currentTimeMillis()
        if (key == loadedKey && now - loadedAt < FRESH_MS) { publish(blocked, wavlakeIds); return }
        if (key != loadedKey) { received = emptyList(); _tracks.value = emptyList() }
        loadedKey = key
        loadedAt = now
        if (authors.isEmpty()) return
        nostrService.fetchRelayLists(authors)
        val plan = NostrMusicRelayPlan.plan(
            authors = authors, writeRelays = nostrService.outboxRelays.value,
            readRelays = configStore.config.value.readRelays,
            ownRelays = NostrMusicRelayPlan.ownRelays(configStore.config.value.writeRelays),
        )
        viewModelScope.launch {
            val events = withContext(Dispatchers.IO) {
                suspend fun read(relay: String, who: List<String>) = who.chunked(AUTHORS_PER_REQUEST).map { chunk ->
                    async {
                        NostrMusicFetch.paged(NostrTrack.KINDS, chunk) { f ->
                            nostrService.queryRawEvents(listOf(f), listOf(relay), timeoutMs = 8_000L)
                        }
                    }
                }
                val outbox = plan.flatMap { (relay, who) -> read(relay, who) }.awaitAll().flatten()
                // Follows whose own relays had no songs (weev: his are on primal and basspistol only).
                val silent = NostrMusicFetch.silentAuthors(authors, outbox)
                outbox + if (silent.isEmpty()) emptyList() else read(NostrMusicFetch.FALLBACK_RELAY, silent).awaitAll().flatten()
            }
            if (loadedKey != key) return@launch
            val parsed = withContext(Dispatchers.Default) { events.distinctBy { (it["id"] as? JsonPrimitive)?.contentOrNull }.mapNotNull(::trackFrom) }
            if (parsed.isEmpty() && received.isNotEmpty()) return@launch   // nothing answered: keep what is shown
            received = parsed
            publish(blocked, wavlakeIds)
        }
    }

    /** Judges again (a block, Wavlake's lists arriving) without a new fetch. */
    fun publish(blocked: Set<String>, wavlakeIds: Set<String>) {
        lastBlocked = blocked
        lastWavlakeIds = wavlakeIds
        val mutes = configStore.config.value.muteRulesForActiveAccount()
        val lowerBlocked = blocked.map(String::lowercase).toSet()
        // Only the active account's own just-published songs: another account on this phone's stay out of its tab.
        val mine = PublishedSongs.songs.value.filter { it.pubkey.equals(nostrService.activeHexPubkey, ignoreCase = true) }
        val shown = PublishedSongs.merged(received, mine).filter { it.pubkey !in lowerBlocked && !NostrTrack.isMuted(it, mutes) }
        _tracks.value = NostrTrack.removingWavlake(NostrTrack.latest(shown), wavlakeIds)
    }

    fun loadProfiles(pubkeys: Collection<String>) {
        val missing = pubkeys.filter { it !in profiles.value }
        if (missing.isNotEmpty()) nostrService.fetchMissingProfiles(missing)
    }

    companion object {
        private const val FRESH_MS = 10 * 60 * 1000L
        /** Authors per REQ: some relays refuse long author lists. */
        private const val AUTHORS_PER_REQUEST = 300

        /** A signature-checked song event, or null. */
        fun trackFrom(ev: JsonObject): NostrTrack? {
            fun str(k: String) = (ev[k] as? JsonPrimitive)?.contentOrNull
            val id = str("id") ?: return null
            val pubkey = str("pubkey") ?: return null
            val kind = str("kind")?.toIntOrNull() ?: return null
            val createdAt = (ev["created_at"] as? JsonPrimitive)?.longOrNull ?: return null
            val tags = (ev["tags"] as? JsonArray)?.map { tag ->
                (tag as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.contentOrNull }.orEmpty()
            } ?: return null
            val track = NostrTrack.parse(kind, id, pubkey, createdAt, tags) ?: return null
            return if (HavenBridge.verifyEvent(ev.toString())) track else null
        }
    }
}
