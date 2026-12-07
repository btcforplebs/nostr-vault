package com.nostrvault.ui.screens.audio

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.muteRulesForActiveAccount
import com.nostrvault.relay.HavenBridge
import com.nostrvault.service.NostrService
import com.nostrvault.service.audio.NostrMusicRelayPlan
import com.nostrvault.service.audio.NostrNowPlaying
import com.nostrvault.service.fetchRelayLists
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
 * "Listening now": your follows' music status (kind 30315 `d` music, gruuv fit item 5), read on their song relays
 * ([NostrMusicRelayPlan]), minus blocks and statuses the mute list hides (a muted word). Re-read at most every 2 minutes. iOS: NostrNowPlayingSource.
 */
@HiltViewModel
class NostrNowPlayingViewModel @Inject constructor(
    private val nostrService: NostrService,
    private val configStore: ConfigStore,
) : ViewModel() {
    private val _listening = MutableStateFlow<List<NostrNowPlaying>>(emptyList())
    val listening: StateFlow<List<NostrNowPlaying>> = _listening.asStateFlow()
    val profiles: StateFlow<Map<String, FeedProfile>> = nostrService.profiles
    private var received: List<NostrNowPlaying> = emptyList()
    private var loadedKey: String? = null
    private var loadedAt = 0L

    fun load(follows: Set<String>, blocked: Set<String>) {
        val lowerBlocked = blocked.map(String::lowercase).toSet()
        val authors = follows.filter { it.lowercase() !in lowerBlocked }
        val key = authors.sorted().hashCode().toString()
        val nowMs = System.currentTimeMillis()
        if (key == loadedKey && nowMs - loadedAt < FRESH_MS) { publish(lowerBlocked); return }
        if (key != loadedKey) { received = emptyList(); _listening.value = emptyList() }
        loadedKey = key
        loadedAt = nowMs
        if (authors.isEmpty()) return
        nostrService.fetchRelayLists(authors)
        val plan = NostrMusicRelayPlan.plan(
            authors = authors, writeRelays = nostrService.outboxRelays.value,
            readRelays = configStore.config.value.readRelays,
            ownRelays = NostrMusicRelayPlan.ownRelays(configStore.config.value.writeRelays),
        )
        val now = nowMs / 1000
        viewModelScope.launch {
            val events = withContext(Dispatchers.IO) {
                plan.flatMap { (relay, who) -> who.chunked(AUTHORS_PER_REQUEST).map { relay to it } }.map { (relay, chunk) ->
                    async { nostrService.queryRawEvents(listOf(NostrNowPlaying.filter(chunk, now)), listOf(relay), timeoutMs = 6_000L) }
                }.awaitAll().flatten()
            }
            if (loadedKey != key) return@launch
            val wanted = authors.map(String::lowercase).toSet()
            received = withContext(Dispatchers.Default) {
                events.distinctBy { (it["id"] as? JsonPrimitive)?.contentOrNull }.mapNotNull(::statusFrom).filter { it.pubkey in wanted }
            }
            publish(lowerBlocked)
            val missing = _listening.value.map { it.pubkey }.filter { it !in profiles.value }
            if (missing.isNotEmpty()) nostrService.fetchMissingProfiles(missing)
        }
    }

    private fun publish(lowerBlocked: Set<String>) {
        val mutes = configStore.config.value.muteRulesForActiveAccount()
        _listening.value = NostrNowPlaying.current(received, System.currentTimeMillis() / 1000)
            .filter { it.pubkey !in lowerBlocked && !mutes.hides(it.eventId, it.text, emptyList()) }
    }

    companion object {
        private const val FRESH_MS = 2 * 60 * 1000L
        private const val AUTHORS_PER_REQUEST = 300

        /** A signature-checked music status, or null. */
        fun statusFrom(ev: JsonObject): NostrNowPlaying? {
            fun str(k: String) = (ev[k] as? JsonPrimitive)?.contentOrNull
            val id = str("id") ?: return null
            val pubkey = str("pubkey") ?: return null
            val kind = str("kind")?.toIntOrNull() ?: return null
            val createdAt = (ev["created_at"] as? JsonPrimitive)?.longOrNull ?: return null
            val tags = (ev["tags"] as? JsonArray)?.map { tag ->
                (tag as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.contentOrNull }.orEmpty()
            } ?: return null
            val status = NostrNowPlaying.parse(kind, id, pubkey, createdAt, tags, str("content").orEmpty()) ?: return null
            return if (HavenBridge.verifyEvent(ev.toString())) status else null
        }
    }
}
