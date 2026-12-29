package com.nostrvault.ui.screens.audio

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.muteRulesForActiveAccount
import com.nostrvault.relay.HavenBridge
import com.nostrvault.service.NostrService
import com.nostrvault.service.fetchRelayLists
import com.nostrvault.service.audio.NostrMusicFetch
import com.nostrvault.service.audio.NostrMusicRelayPlan
import com.nostrvault.service.audio.NostrPlaylist
import com.nostrvault.service.audio.NostrTrack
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
 * Playlists your follows posted on Nostr (kind 34139, gruuv fit item 4), read on the same relays as their songs
 * ([NostrMusicRelayPlan]). Opening one resolves its songs from the ones already loaded and asks your read relays for
 * the rest by author + `d`. Blocks and mutes apply. iOS: NostrPlaylistSource.swift.
 */
@HiltViewModel
class NostrPlaylistsViewModel @Inject constructor(
    private val nostrService: NostrService,
    private val configStore: ConfigStore,
) : ViewModel() {
    private val _playlists = MutableStateFlow<List<NostrPlaylist>>(emptyList())
    val playlists: StateFlow<List<NostrPlaylist>> = _playlists.asStateFlow()
    /** Songs fetched for opened playlists, by address. */
    private val _extra = MutableStateFlow<Map<String, NostrTrack>>(emptyMap())
    val extra: StateFlow<Map<String, NostrTrack>> = _extra.asStateFlow()

    /** Opened playlists none of whose songs came back, by address; opening one again asks again. */
    private val _notFound = MutableStateFlow<Set<String>>(emptySet())
    val notFound: StateFlow<Set<String>> = _notFound.asStateFlow()

    private var loadedKey: String? = null
    private var loadedAt = 0L
    private val asked = mutableSetOf<String>()

    fun load(follows: Set<String>, blocked: Set<String>) {
        val lowerBlocked = blocked.map(String::lowercase).toSet()
        val authors = follows.filter { it.lowercase() !in lowerBlocked }
        val key = authors.sorted().hashCode().toString()
        val now = System.currentTimeMillis()
        if (key == loadedKey && now - loadedAt < FRESH_MS) return
        if (key != loadedKey) _playlists.value = emptyList()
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
                plan.flatMap { (relay, who) -> who.chunked(AUTHORS_PER_REQUEST).map { relay to it } }.map { (relay, chunk) ->
                    async {
                        NostrMusicFetch.paged(listOf(NostrPlaylist.KIND), chunk, limit = PAGE) { f ->
                            nostrService.queryRawEvents(listOf(f), listOf(relay), timeoutMs = 8_000L)
                        }
                    }
                }.awaitAll().flatten()
            }
            if (loadedKey != key) return@launch
            val wanted = authors.map(String::lowercase).toSet()
            val parsed = withContext(Dispatchers.Default) {
                NostrPlaylist.latest(events.distinctBy { (it["id"] as? JsonPrimitive)?.contentOrNull }.mapNotNull(::playlistFrom))
                    .filter { it.pubkey in wanted && it.pubkey !in lowerBlocked }
            }
            if (parsed.isEmpty() && _playlists.value.isNotEmpty()) return@launch
            _playlists.value = parsed
            val missing = parsed.map { it.pubkey }.distinct().filter { it !in nostrService.profiles.value }
            if (missing.isNotEmpty()) nostrService.fetchMissingProfiles(missing)
        }
    }

    /** Asks your read relays for the songs of [list] that [loaded] lacks (once per playlist). */
    fun open(list: NostrPlaylist, loaded: Collection<NostrTrack>, blocked: Set<String>) {
        if (!asked.add(list.address)) return
        _notFound.value = _notFound.value - list.address
        val missing = NostrPlaylist.missing(list, loaded + _extra.value.values)
        if (missing.isEmpty()) return
        val relays = configStore.config.value.readRelays
        viewModelScope.launch {
            val events = withContext(Dispatchers.IO) {
                missing.map { (pk, ds) ->
                    async { nostrService.queryRawEvents(listOf(songsFilter(pk, ds)), relays, timeoutMs = 8_000L) }
                }.awaitAll().flatten()
            }
            val mutes = configStore.config.value.muteRulesForActiveAccount()
            val lowerBlocked = blocked.map(String::lowercase).toSet()
            val tracks = withContext(Dispatchers.Default) {
                NostrTrack.latest(events.mapNotNull(NostrMusicViewModel::trackFrom))
                    .filter { it.pubkey !in lowerBlocked && !NostrTrack.isMuted(it, mutes) }
            }
            _extra.value = _extra.value + tracks.associateBy { it.address }
            if (NostrPlaylist.songs(list, loaded + _extra.value.values).isEmpty()) {
                _notFound.value = _notFound.value + list.address
                asked.remove(list.address)
            }
        }
    }

    companion object {
        private const val FRESH_MS = 10 * 60 * 1000L
        private const val AUTHORS_PER_REQUEST = 300
        private const val PAGE = 200

        fun songsFilter(pubkey: String, ds: List<String>): String =
            """{"kinds":[${NostrTrack.KINDS.joinToString(",")}],"authors":["$pubkey"],"#d":[${ds.joinToString(",") { kotlinx.serialization.json.JsonPrimitive(it).toString() }}]}"""

        /** A signature-checked playlist event, or null. */
        fun playlistFrom(ev: JsonObject): NostrPlaylist? {
            fun str(k: String) = (ev[k] as? JsonPrimitive)?.contentOrNull
            val id = str("id") ?: return null
            val pubkey = str("pubkey") ?: return null
            val kind = str("kind")?.toIntOrNull() ?: return null
            val createdAt = (ev["created_at"] as? JsonPrimitive)?.longOrNull ?: return null
            val tags = (ev["tags"] as? JsonArray)?.map { tag ->
                (tag as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.contentOrNull }.orEmpty()
            } ?: return null
            val list = NostrPlaylist.parse(kind, id, pubkey, createdAt, tags, str("content").orEmpty()) ?: return null
            return if (HavenBridge.verifyEvent(ev.toString())) list else null
        }
    }
}
