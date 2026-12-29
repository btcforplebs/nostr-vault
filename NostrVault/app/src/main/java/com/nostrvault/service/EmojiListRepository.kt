package com.nostrvault.service

import android.content.Context
import android.util.Log
import com.nostrvault.data.local.ConfigStore
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import java.io.File
import javax.inject.Inject
import javax.inject.Singleton

/**
 * The account's own custom emoji, read from Nostr and never written here:
 * the newest kind 10030 (NIP-51), its single `emoji` tags, and the 30030 sets
 * its `a` tags add. Cached on disk so the picker has them at once; refreshed
 * at launch and whenever the picker opens. The Emoji page adds and removes
 * sets ([com.nostrvault.service.emoji.EmojiListSave]).
 */
@Singleton
class EmojiListRepository @Inject constructor(
    private val nostrService: NostrService,
    private val configStore: ConfigStore,
    @ApplicationContext private val context: Context,
) {
    @Serializable
    data class EmojiSet(
        val address: String,
        val title: String,
        val emojis: List<CustomEmoji>,
        /** The set's author and picture, for the Emoji page (older caches lack them). */
        val author: String = "",
        val image: String? = null,
    )

    /** [owner]'s emoji: [single] saved one by one, then whole [sets]. */
    @Serializable
    data class Library(
        val owner: String = "",
        val single: List<CustomEmoji> = emptyList(),
        val sets: List<EmojiSet> = emptyList(),
    ) {
        val isEmpty: Boolean get() = single.isEmpty() && sets.all { it.emojis.isEmpty() }
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val json = Json { ignoreUnknownKeys = true }
    private val cacheFile get() = File(context.filesDir, "emoji_library.json")

    private val _library = MutableStateFlow(Library())
    val library: StateFlow<Library> = _library.asStateFlow()

    /** Each set's signed 30030 as last fetched, by address: what the Emoji page resends and keeps in the vault. */
    private val _setEvents = MutableStateFlow<Map<String, NostrEvent>>(emptyMap())
    val setEvents: StateFlow<Map<String, NostrEvent>> = _setEvents.asStateFlow()

    /** The newest 10030 the last refresh found (null: none, or not read yet). */
    @Volatile
    var listEvent: NostrEvent? = null
        private set

    private var refreshing: Job? = null

    /** Whose list [refreshing] reads. */
    @Volatile
    private var refreshingOwner: String? = null
    private var lastRefreshMs = 0L

    /** The last load fetched up to [MAX_SETS_PAGE] sets (the Emoji page), not just [MAX_SETS_PICKER]. */
    @Volatile
    private var lastWide = false

    /** Reads the saved library, which a refresh falls back on for a set no relay sends. */
    private val cacheRead: Job

    init {
        cacheRead = scope.launch {
            runCatching { json.decodeFromString(Library.serializer(), cacheFile.readText()) }
                .getOrNull()
                ?.let { if (_library.value.owner.isEmpty()) _library.value = it }
        }
    }

    /**
     * Asks the relays again, at most once a minute. Shows nothing of another account's. [wide]: the Emoji page, which
     * fetches up to [MAX_SETS_PAGE] sets; the picker fetches [MAX_SETS_PICKER] and keeps the rest as last fetched.
     */
    fun refresh(force: Boolean = false, wide: Boolean = false) {
        if (force || (wide && !lastWide)) lastRefreshMs = 0
        val owner = nostrService.activeHexPubkey
        if (owner.isEmpty()) return
        if (_library.value.owner.isNotEmpty() && _library.value.owner != owner) {
            _library.value = Library(owner)
            listEvent = null
        }
        val now = System.currentTimeMillis()
        val inFlight = refreshingOwner.takeIf { refreshing?.isActive == true }
        when (nextRead(inFlight, owner, force, now - lastRefreshMs >= REFRESH_EVERY_MS)) {
            NextRead.SKIP -> return
            NextRead.REPLACE -> refreshing?.cancel()
            NextRead.START -> Unit
        }
        lastRefreshMs = now
        refreshingOwner = owner
        lastWide = wide
        val maxSets = if (wide) MAX_SETS_PAGE else MAX_SETS_PICKER
        refreshing = scope.launch {
            cacheRead.join()
            val kept = _library.value.takeIf { it.owner == owner }?.sets.orEmpty()
            runCatching { load(owner, maxSets, kept) }
                .onFailure { Log.w(TAG, "emoji list not loaded: ${it.message}") }
                .getOrNull()
                ?.let { loaded ->
                    if (nostrService.activeHexPubkey != owner) return@launch
                    _library.value = loaded
                    runCatching { cacheFile.writeText(json.encodeToString(Library.serializer(), loaded)) }
                }
        }
    }

    private suspend fun load(owner: String, maxSets: Int, kept: List<EmojiSet>): Library? {
        val ask = askRelays(owner)
        val list = nostrService.lookupNewestReplaceable(10030, owner, ask).event ?: return null
        if (nostrService.activeHexPubkey != owner) return null
        // A replaced read (refresh cancelled it) must not write its older list over the new one (Tron, #3881).
        kotlinx.coroutines.currentCoroutineContext().ensureActive()
        listEvent = list
        val parsed = EmojiListParse.list(list.tags)
        val found = kotlinx.coroutines.coroutineScope {
            parsed.setAddresses.take(maxSets).map { address ->
                async {
                    val ref = EmojiListParse.setRef(address) ?: return@async null
                    val event = nostrService.lookupNewestReplaceable(
                        30030, ref.pubkey, ask + askRelays(ref.pubkey), dTag = ref.d,
                    ).event ?: return@async null
                    _setEvents.value = _setEvents.value + (address to event)
                    EmojiListParse.set(address, event.tags)
                }
            }.awaitAll().filterNotNull()
        }
        return Library(owner, parsed.single, setsNow(parsed.setAddresses, maxSets, found, kept))
    }

    private fun askRelays(pubkey: String): List<String> =
        (nostrService.relayLists.value[pubkey].orEmpty() + configStore.config.value.readRelays +
            NostrService.PROFILE_RELAYS).distinct()

    /** What a refresh does with the read in flight (iOS #3117). */
    enum class NextRead { SKIP, START, REPLACE }

    companion object {
        /**
         * A read in flight for [inFlightOwner] (null: none) and a refresh asked for [owner]. Another account's read
         * in flight is replaced, as is any read when [force]d (after a switch or a save it may hold the old list);
         * otherwise a read starts only when [due] (a minute since the last one, or forced).
         */
        fun nextRead(inFlightOwner: String?, owner: String, force: Boolean, due: Boolean): NextRead = when {
            inFlightOwner != null -> if (inFlightOwner != owner || force) NextRead.REPLACE else NextRead.SKIP
            due || force -> NextRead.START
            else -> NextRead.SKIP
        }

        private const val TAG = "EmojiList"
        private const val REFRESH_EVERY_MS = 60_000L
        /** Sets fetched per refresh; each is a lookup across the relays. 100 for the Emoji page (plan §4.3), 20 for the picker. */
        const val MAX_SETS_PAGE = 100
        const val MAX_SETS_PICKER = 20

        /**
         * The sets a refresh shows, in list order. One no relay sent keeps what was shown before ([kept]) rather than
         * drop out of the picker (iOS `EmojiListParse.sets`).
         */
        internal fun setsNow(addresses: List<String>, maxSets: Int, found: List<EmojiSet>, kept: List<EmojiSet>): List<EmojiSet> {
            val byAddress = kept.associateBy { it.address } + found.associateBy { it.address }
            return addresses.take(maxSets).mapNotNull { byAddress[it] } + keptBeyond(addresses, maxSets, kept)
        }

        /** A narrow refresh keeps the sets past [maxSets] (up to the page's 100) as the last wide one fetched them, in list order. */
        internal fun keptBeyond(addresses: List<String>, maxSets: Int, kept: List<EmojiSet>): List<EmojiSet> {
            val byAddress = kept.associateBy { it.address }
            return addresses.take(MAX_SETS_PAGE).drop(maxSets).mapNotNull { byAddress[it] }
        }
    }
}

/** Reading kinds 10030 and 30030. Pure, so it is testable apart from the relays. */
object EmojiListParse {
    data class ListTags(val single: List<CustomEmoji>, val setAddresses: List<String>)
    data class SetRef(val pubkey: String, val d: String)

    /** A 10030's tags: valid `emoji` tags (first per shortcode) and its 30030 `a` refs. */
    fun list(tags: List<List<String>>): ListTags = ListTags(
        single = CustomEmoji.fromTags(tags).values.toList(),
        setAddresses = tags.filter { it.size >= 2 && it[0] == "a" && setRef(it[1]) != null }
            .map { it[1] }.distinct(),
    )

    /** `30030:<64 hex>:<d>`, or null. */
    fun setRef(address: String): SetRef? {
        val parts = address.split(":", limit = 3)
        if (parts.size != 3 || parts[0] != "30030") return null
        if (!parts[1].matches(Regex("^[0-9a-f]{64}$"))) return null
        return SetRef(parts[1], parts[2])
    }

    /** A 30030's title and emoji, each tagged with the set's [address]. */
    fun set(address: String, tags: List<List<String>>): EmojiListRepository.EmojiSet {
        val title = tags.firstOrNull { it.size >= 2 && it[0] == "title" }?.get(1)?.takeIf { it.isNotBlank() }
            ?: tags.firstOrNull { it.size >= 2 && it[0] == "d" }?.get(1)?.takeIf { it.isNotBlank() }
            ?: "Emoji set"
        val emojis = CustomEmoji.fromTags(tags).values.map { it.copy(setAddress = address) }
        val image = tags.firstOrNull { it.size >= 2 && it[0] == "image" }?.get(1)?.takeIf(CustomEmoji::isValidURL)
        return EmojiListRepository.EmojiSet(address, title, emojis, setRef(address)?.pubkey.orEmpty(), image)
    }
}
