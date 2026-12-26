package com.nostrvault.service

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.relay.HavenBridge
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import javax.inject.Inject
import javax.inject.Singleton

/**
 * The active account's bookmarks (kind 10003): whether a note is one, the tap that adds or removes it, and what
 * the Bookmarks page lists. Reads the newest list from this device's vault and the account's relays; every change
 * goes through [publishBookmarkImpl], the merged-list path the other lists use. Twin of iOS `BookmarkService.swift`.
 */
@Singleton
class BookmarkService @Inject constructor(
    private val configStore: ConfigStore,
    private val nostrService: NostrService,
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val readLock = Mutex()

    /** The newest list known for the active account; null when there is none yet. */
    private val _list = MutableStateFlow<NostrEvent?>(null)
    val list: StateFlow<NostrEvent?> = _list.asStateFlow()

    private val _saving = MutableStateFlow<Set<BookmarkList.Entry>>(emptySet())
    val saving: StateFlow<Set<BookmarkList.Entry>> = _saving.asStateFlow()

    /** The private bookmarks of [list], decrypted once per list version. */
    private val _privateSet = MutableStateFlow<Pair<String, Set<BookmarkList.Entry>>?>(null)
    val privateSet: StateFlow<Pair<String, Set<BookmarkList.Entry>>?> = _privateSet.asStateFlow()

    /** Each account's private bookmarks opened since the app started, and the list they came from. */
    private val opened = java.util.concurrent.ConcurrentHashMap<String, Pair<String, Set<BookmarkList.Entry>>>()

    /** [hex]'s private bookmarks if that account already opened them; never asks a signer. */
    fun openedPrivate(hex: String): Set<BookmarkList.Entry> = opened[hex]?.second.orEmpty()

    @Volatile private var author = ""
    @Volatile private var loadedAt = 0L

    /** An account's bookmarks, and which of them are private: read together, so an id's privacy travels with it. */
    internal data class Saved(
        val entries: List<BookmarkList.Entry> = emptyList(),
        val private: Set<BookmarkList.Entry> = emptySet(),
        /** When the list they came from was made; 0 when no list answered. */
        val at: Long = 0,
    )

    /** This device's vault first, then the account's own relays and a few read relays. */
    internal suspend fun listRelays(hex: String): List<String> = sources(hex)

    /**
     * [hex]'s bookmarks as the newest list on [urls] has them, for the Vault's
     * search over every account. Private ones only if that account opened this
     * very list already: nothing is decrypted here. [Saved.private] names every
     * bookmark known to be private, also when an older list here shows it as public.
     */
    internal suspend fun savedEntries(hex: String, urls: List<String>): Saved {
        val filter = "{\"kinds\":[${BookmarkList.KIND}],\"authors\":[\"$hex\"],\"limit\":5}"
        val asked = runCatching { query(listOf(filter), urls) }
            .onFailure { if (it is kotlinx.coroutines.CancellationException) throw it }.getOrDefault(emptyList())
        val newest = (asked.mapNotNull(::eventOf) + listOfNotNull(_list.value))
            .filter { it.pubkey == hex && it.kind == BookmarkList.KIND }
            .maxWithOrNull(compareBy<NostrEvent> { it.createdAt }.thenByDescending { it.id }) ?: return Saved()
        val known = opened[hex]
        val shown = known?.takeIf { it.first == newest.id }?.second.orEmpty()
        return Saved((BookmarkList.entries(newest.tags) + shown).distinct(), known?.second.orEmpty(), newest.createdAt)
    }

    private suspend fun sources(hex: String): List<String> {
        val config = configStore.config.value
        return (listOfNotNull(config.localRelayURL("")) + nostrService.ownListRelays(hex) + config.readRelays.take(3)).distinct()
    }

    private fun eventOf(obj: JsonObject): NostrEvent? = runCatching {
        if (!verify(obj.toString())) return null
        NostrEvent(
            id = obj["id"]!!.jsonPrimitive.content,
            pubkey = obj["pubkey"]!!.jsonPrimitive.content,
            createdAt = obj["created_at"]!!.jsonPrimitive.longOrNull!!,
            kind = obj["kind"]!!.jsonPrimitive.content.toInt(),
            tags = obj["tags"]?.jsonArray?.map { t -> t.jsonArray.map { it.jsonPrimitive.contentOrNull.orEmpty() } }.orEmpty(),
            content = obj["content"]?.jsonPrimitive?.contentOrNull.orEmpty(),
            sig = obj["sig"]!!.jsonPrimitive.content,
        )
    }.getOrNull()

    /** Reads the newest list again when it is older than five minutes or the account changed ([force] always). */
    suspend fun refresh(force: Boolean = false) = readLock.withLock {
        val hex = configStore.activeAccountHexPubkey.value
        if (hex.isEmpty()) { _list.value = null; author = ""; return@withLock }
        if (!force && hex == author && System.currentTimeMillis() - loadedAt < 300_000) return@withLock
        if (hex != author) _list.value = null
        author = hex
        val found = runCatching {
            nostrService.queryRawEvents(listOf("{\"kinds\":[${BookmarkList.KIND}],\"authors\":[\"$hex\"],\"limit\":5}"), sources(hex))
        }.getOrDefault(emptyList()).mapNotNull(::eventOf)
        if (configStore.activeAccountHexPubkey.value != hex) return@withLock
        val newest = found.filter { it.pubkey == hex && it.kind == BookmarkList.KIND }
            .maxWithOrNull(compareBy<NostrEvent> { it.createdAt }.thenByDescending { it.id })
        if (newest != null && newest.createdAt >= (_list.value?.createdAt ?: 0)) _list.value = newest
        loadedAt = System.currentTimeMillis()
        openPrivate()
    }

    /** Decrypts the private part of [list] when it changed, so the menu can say "Bookmarked privately". */
    private suspend fun openPrivate() {
        val list = _list.value ?: run { _privateSet.value = null; return }
        if (_privateSet.value?.first == list.id) return
        // A failed unlock is not "no private bookmarks": nothing is saved, and the next refresh tries again.
        val entries = unlock(list)?.toSet() ?: return
        opened[list.pubkey] = list.id to entries
        if (_list.value?.id == list.id) _privateSet.value = list.id to entries
    }

    /** What the item for [entry] offers, given the [list] and [privateSet] the caller collected. */
    fun menuState(list: NostrEvent?, privateSet: Pair<String, Set<BookmarkList.Entry>>?, entry: BookmarkList.Entry): BookmarkList.MenuState {
        if (list == null || list.pubkey != configStore.activeAccountHexPubkey.value) return BookmarkList.MenuState.ADD
        val priv = privateSet?.takeIf { it.first == list.id }?.second.orEmpty()
        return BookmarkList.menuState(list.tags, priv, entry)
    }

    fun refreshInBackground() { scope.launch { refresh() } }

    fun entry(id: String, pubkey: String, kind: Int, tags: List<List<String>>) = BookmarkList.entry(id, pubkey, kind, tags)

    val canSign: Boolean get() = !nostrService.isReadOnlyAccount() &&
        nostrService.forceOwnerFor(configStore.config.value.activeOrOwnerNpub()) != null

    /**
     * Adds or removes [entry] on the newest list fetched now; [onDone] gets what to tell the person, on the main thread.
     * Never runs for a read-only sign-in.
     */
    fun toggle(entry: BookmarkList.Entry, onDone: (String) -> Unit) {
        if (!canSign) return
        val hex = configStore.activeAccountHexPubkey.value
        val npub = configStore.config.value.activeOrOwnerNpub()
        val forceOwner = nostrService.forceOwnerFor(npub) ?: return
        if (hex.isEmpty() || entry in _saving.value) return
        val state = menuState(_list.value, _privateSet.value, entry)
        if (state == BookmarkList.MenuState.PRIVATELY) return
        val on = state == BookmarkList.MenuState.ADD
        _saving.update { it + entry }
        scope.launch {
            val tell: suspend (String) -> Unit = { msg -> withContext(Dispatchers.Main) { onDone(msg) } }
            val result = nostrService.publishBookmarkImpl(entry, on, hex, forceOwner)
            _saving.update { it - entry }
            when (result) {
                is BookmarkList.Publish.Saved -> {
                    if (configStore.activeAccountHexPubkey.value == hex && result.event.pubkey == hex) {
                        _list.value = result.event
                        loadedAt = System.currentTimeMillis()
                        openPrivate()
                    }
                    tell(if (on) "Bookmarked" else "Bookmark removed")
                }
                is BookmarkList.Publish.Unchanged -> {
                    if (result.base != null && configStore.activeAccountHexPubkey.value == hex && result.base.pubkey == hex) {
                        _list.value = result.base
                    }
                    tell(if (on) "Bookmarked" else "Bookmark removed")
                }
                is BookmarkList.Publish.Failed -> tell("Bookmark not saved: ${result.why ?: "your relays didn't answer"}")
            }
        }
    }

    /** The private bookmarks, decrypted with the active account's key; empty when none or they can't be opened here. */
    suspend fun privateEntries(): List<BookmarkList.Entry> {
        val list = _list.value ?: return emptyList()
        return unlock(list).orEmpty()
    }

    /** The private part of [list]: empty when it has none, null when it can't be opened here. */
    private suspend fun unlock(list: NostrEvent): List<BookmarkList.Entry>? {
        if (list.content.isBlank()) return emptyList()
        if (list.pubkey != configStore.activeAccountHexPubkey.value) return null
        val plain = runCatching { nostrService.decryptOwnList(list.pubkey, list.content, list.content.contains("?iv=")) }
            .onFailure { if (it is kotlinx.coroutines.CancellationException) throw it }.getOrNull() ?: return null
        if (runCatching { Json.parseToJsonElement(plain).jsonArray }.isFailure) return null
        return BookmarkList.privateEntries(plain)
    }

    // Seams for tests.
    internal var query: suspend (List<String>, List<String>) -> List<JsonObject> = { filters, urls ->
        nostrService.queryRawEvents(filters, urls)
    }
    internal var verify: (String) -> Boolean = { HavenBridge.verifyEvent(it) }
    /** Which of the given entries to treat as private: all but those the active account's list shows in public. */
    internal var privateNow: suspend (List<BookmarkList.Entry>) -> Set<BookmarkList.Entry> = { asked ->
        val list = _list.value
        val known = _privateSet.value?.takeIf { it.first == list?.id }?.second.orEmpty()
        asked.toSet() - (BookmarkList.entries(list?.tags.orEmpty()).toSet() - known)
    }
    internal var relays: suspend (String) -> Relays = { hex ->
        val config = configStore.config.value
        Relays(listOfNotNull(config.localRelayURL("")), nostrService.ownListRelays(hex), config.readRelays.take(3))
    }

    /** Where bookmarked events are looked up: this device's vault, the account's own relays, a few read relays. */
    data class Relays(val vault: List<String>, val own: List<String>, val read: List<String>)

    /**
     * The events behind [entries], by entry. This device's vault is asked
     * first; only what it lacks goes out. A private bookmark's id is never
     * sent to a read relay, only to the account's own relays: which posts you
     * bookmarked privately is the private part. Another account's search
     * names its [owner] and which of [entries] are its [private] ones.
     */
    suspend fun events(
        entries: List<BookmarkList.Entry>,
        owner: String = configStore.activeAccountHexPubkey.value,
        private: Set<BookmarkList.Entry>? = null,
    ): Map<BookmarkList.Entry, NostrEvent> {
        if (entries.isEmpty()) return emptyMap()
        val r = relays(owner)
        val out = fetch(entries, r.vault).toMutableMap()
        val left = entries.filter { it !in out }
        if (left.isEmpty()) return out
        val secret = private ?: runCatching { privateNow(left) }.onFailure { if (it is kotlinx.coroutines.CancellationException) throw it }
            .getOrDefault(left.toSet())
        out += fetch(left.filter { it !in secret }, (r.own + r.read).distinct() - r.vault.toSet())
        out += fetch(left.filter { it in secret }, r.own.distinct() - r.vault.toSet())
        return out
    }

    /** The events behind [entries] that [urls] hold. */
    internal suspend fun fetch(entries: List<BookmarkList.Entry>, urls: List<String>): Map<BookmarkList.Entry, NostrEvent> {
        if (entries.isEmpty() || urls.isEmpty()) return emptyMap()
        val out = mutableMapOf<BookmarkList.Entry, NostrEvent>()
        // Only 64-hex ids and pubkeys go into a filter: they are written into its JSON as they are, and one
        // malformed tag on the list would break the whole request.
        val hex64 = Regex("^[0-9a-f]{64}$")
        val ids = entries.filterIsInstance<BookmarkList.Entry.Event>().map { it.id }.filter { hex64.matches(it) }
        for (chunk in ids.chunked(100)) {
            val filter = "{\"ids\":[${chunk.joinToString(",") { "\"$it\"" }}]}"
            runCatching { query(listOf(filter), urls) }.getOrDefault(emptyList())
                .mapNotNull(::eventOf).filter { it.id in chunk }
                .forEach { out[BookmarkList.Entry.Event(it.id)] = it }
        }
        // Addresses grouped by kind and author; a filter matches every combination of its values, so each
        // result is checked against a wanted coordinate.
        val wanted = entries.filterIsInstance<BookmarkList.Entry.Address>().toSet()
        val groups = wanted.mapNotNull { it.parts }.filter { hex64.matches(it.second) }.groupBy { it.first to it.second }
        for ((key, coords) in groups) {
            val ds = coords.joinToString(",") { "\"${it.third.replace("\\", "\\\\").replace("\"", "\\\"")}\"" }
            val filter = "{\"kinds\":[${key.first}],\"authors\":[\"${key.second}\"],\"#d\":[$ds]}"
            runCatching { query(listOf(filter), urls) }.getOrDefault(emptyList())
                .mapNotNull(::eventOf).forEach { ev ->
                    val entry = BookmarkList.entry(ev.id, ev.pubkey, ev.kind, ev.tags)
                    if (entry in wanted && (out[entry]?.createdAt ?: -1) < ev.createdAt) out[entry] = ev
                }
        }
        return out
    }
}
