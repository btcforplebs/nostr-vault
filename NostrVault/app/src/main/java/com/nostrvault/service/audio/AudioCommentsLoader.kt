package com.nostrvault.service.audio

import com.nostrvault.data.audio.AudioComment
import com.nostrvault.data.audio.AudioCommentTally
import com.nostrvault.data.audio.AudioCommentTarget
import com.nostrvault.data.audio.AudioComments
import com.nostrvault.data.audio.AudioEvent
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.WebGate
import com.nostrvault.data.model.muteRulesForActiveAccount
import com.nostrvault.relay.HavenBridge
import com.nostrvault.service.FeedService
import com.nostrvault.service.NostrEvent
import com.nostrvault.service.NostrService
import com.nostrvault.service.fetchRelayLists
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.longOrNull

/**
 * Reads and writes comments and likes for one Audio item (plan B7). The rules (what counts, who passes) live in
 * [AudioComments]; this asks relays, re-judges when the web changes, and publishes.
 *
 * Relays, following the feed's rule (no relay the owner did not pick or the author did not list): the owner's read
 * relays, plus a song author's own NIP-65 write relays. Writing signs with the open account, as every other like and
 * reply does, with literal kinds 7 / 17 / 1111. iOS: Services/Audio/AudioCommentsLoader.swift.
 */
class AudioCommentsLoader(
    val target: AudioCommentTarget,
    private val scope: CoroutineScope,
    private val nostrService: NostrService,
    private val configStore: ConfigStore,
    private val feedService: FeedService,
) {
    private val _tally = MutableStateFlow(AudioCommentTally())
    val tally: StateFlow<AudioCommentTally> = _tally.asStateFlow()
    private val _isLoading = MutableStateFlow(false)
    val isLoading: StateFlow<Boolean> = _isLoading.asStateFlow()
    private val _isPosting = MutableStateFlow(false)
    val isPosting: StateFlow<Boolean> = _isPosting.asStateFlow()
    /** Set by your own like until the relays echo it back. */
    private val _likedLocally = MutableStateFlow(false)
    val likedLocally: StateFlow<Boolean> = _likedLocally.asStateFlow()
    private val _postError = MutableStateFlow<String?>(null)
    val postError: StateFlow<String?> = _postError.asStateFlow()

    private var events: List<AudioEvent> = emptyList()
    private var watching = false

    val me: String get() = nostrService.activeHexPubkey.lowercase()
    fun liked(t: AudioCommentTally = _tally.value, local: Boolean = _likedLocally.value) = local || me in t.likers
    /** Your own like counts as soon as you tap. */
    fun likeCount(t: AudioCommentTally = _tally.value, local: Boolean = _likedLocally.value) =
        t.likers.size + if (local && me !in t.likers) 1 else 0

    fun load() {
        if (!watching) {
            watching = true
            // The web or the one-hop set changing judges the same events again.
            scope.launch { combine(feedService.wotPubkeys, feedService._wotLoosePubkeys) { _, _ -> }.collect { rebuild() } }
        }
        _isLoading.value = true
        scope.launch {
            val relays = buildList {
                addAll(configStore.config.value.readRelays)
                target.author?.let { author ->
                    nostrService.fetchRelayLists(listOf(author))
                    addAll(nostrService.outboxRelays.value[author].orEmpty())
                }
            }.distinct()
            val fetched = withContext(Dispatchers.IO) {
                nostrService.queryRawEvents(target.filters(), relays, timeoutMs = 8_000L)
            }
            val parsed = withContext(Dispatchers.Default) { fetched.mapNotNull(::eventFrom) }
            events = merge(events, parsed)
            rebuild()
            _isLoading.value = false
            val t = _tally.value
            val people = (t.comments.map { it.pubkey } + t.replies.values.flatten().map { it.pubkey }).toSet()
            val missing = people.filter { it !in nostrService.profiles.value }
            if (missing.isNotEmpty()) nostrService.fetchMissingProfiles(missing)
        }
    }

    private fun rebuild() {
        val web = WebGate.Web(
            own = feedService.deviceAccountHexes(),
            web = feedService.wotPubkeys.value + feedService.followedPubkeys.value,
            loose = feedService._wotLoosePubkeys.value,
        )
        _tally.value = AudioComments.tally(
            events, target, web,
            blocked = feedService.blockedHexForActiveAccount(),
            mutes = configStore.config.value.muteRulesForActiveAccount(),
        )
    }

    private val relayHint: String
        get() = com.nostrvault.relay.OutboxHints.of(target.author, nostrService.outboxRelays.value).orEmpty()

    // ── Publishing ──────────────────────────────────────────────────────

    fun like() {
        if (liked() || _isPosting.value) return
        _likedLocally.value = true
        val tags = target.likeTags(relayHint)
        val emoji = configStore.config.value.defaultReactionEmoji
        val isSong = target.likeKind == AudioCommentTarget.REACTION_KIND
        scope.launch {
            // Literal kinds: a like is never anything but a reaction.
            val signed = withContext(Dispatchers.IO) {
                runCatching {
                    if (isSong) nostrService.signEventAsync(kind = 7, content = emoji, tags = tags)
                    else nostrService.signEventAsync(kind = 17, content = emoji, tags = tags)
                }.getOrNull()
            }
            if (signed == null) { _likedLocally.value = false; return@launch }
            withContext(Dispatchers.IO) { nostrService.postEvent(signed) }
            events = merge(events, listOf(eventOf(signed)))
            rebuild()
        }
    }

    /** Posts [text] on the item, or as a reply to [parent]. True once signed and sent, so the view can clear the box. */
    suspend fun comment(text: String, parent: AudioComment? = null): Boolean {
        val body = text.trim()
        if (body.isEmpty() || _isPosting.value) return false
        _isPosting.value = true
        try {
            val tags = target.commentTags(parent, relayHint)
            val signed = withContext(Dispatchers.IO) {
                runCatching { nostrService.signEventAsync(kind = 1111, content = body, tags = tags) }.getOrNull()
            }
            if (signed == null) { _postError.value = "Couldn't sign the comment."; return false }
            _postError.value = null
            withContext(Dispatchers.IO) { nostrService.postEvent(signed) }
            events = merge(events, listOf(eventOf(signed)))
            rebuild()
            return true
        } finally {
            _isPosting.value = false
        }
    }

    companion object {
        /** A signature-checked event, or null. */
        fun eventFrom(ev: JsonObject): AudioEvent? {
            fun str(k: String) = (ev[k] as? JsonPrimitive)?.contentOrNull
            val id = str("id") ?: return null
            val pubkey = str("pubkey") ?: return null
            val kind = str("kind")?.toIntOrNull() ?: return null
            val createdAt = (ev["created_at"] as? JsonPrimitive)?.longOrNull ?: return null
            val tags = (ev["tags"] as? JsonArray)?.map { tag ->
                (tag as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.contentOrNull }.orEmpty()
            } ?: return null
            if (!HavenBridge.verifyEvent(ev.toString())) return null
            return AudioEvent(id, pubkey, createdAt, kind, tags, str("content").orEmpty())
        }

        private fun eventOf(e: NostrEvent) = AudioEvent(e.id, e.pubkey, e.createdAt, e.kind, e.tags, e.content)

        private fun merge(old: List<AudioEvent>, new: List<AudioEvent>): List<AudioEvent> {
            val seen = old.map { it.id }.toHashSet()
            return old + new.filter { seen.add(it.id) }
        }
    }
}
