package com.nostrvault.ui.screens.feed.relays

import android.util.Log
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.local.RelaysFeedPrefs
import com.nostrvault.data.local.RelaysFeedRelays
import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.OlderPages
import com.nostrvault.data.model.groups.RelayVisitedFeed
import com.nostrvault.data.model.muteRulesForActiveAccount
import com.nostrvault.data.remote.WebSocketClient
import com.nostrvault.relay.desktopVaultWssURLs
import com.nostrvault.relay.VerifiedEvents
import com.nostrvault.service.FeedFilterEngine
import com.nostrvault.service.FeedService
import com.nostrvault.service.NostrService
import com.nostrvault.service.PendingPostManager
import com.nostrvault.service.ZapSendService
import com.nostrvault.service.groups.RelayFeedVisit
import com.nostrvault.ui.components.ZapFlight
import com.nostrvault.ui.notification.NotificationManager
import com.nostrvault.ui.screens.NoteRowActions
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray
import javax.inject.Inject

/**
 * The Relays feed (plan §2d): posts from only the relays picked on this
 * device, newest first and live. One socket per picked relay, nothing else:
 * no outbox plan, no local relay or vault, no mode cache, no Blastr. Only
 * what these sockets delivered counts. Names, avatars and counts still come
 * the usual way (they aren't posts). Quoted notes are asked of the picked
 * relays only. Posts pass the same trust gate Global uses (Logen Q2,
 * plan §2f-ANSWERED): your web of trust, or everyone with the shield's
 * Everyone. Blocks, muted words and the spam check apply too. iOS
 * `RelaysFeedModel`.
 */
@HiltViewModel
class RelaysFeedViewModel @Inject constructor(
    private val nostrService: NostrService,
    private val configStore: ConfigStore,
    private val feedService: FeedService,
    private val zapSendService: ZapSendService,
    private val notificationManager: NotificationManager,
    private val pendingPostManager: PendingPostManager,
    private val prefs: RelaysFeedPrefs,
    private val visits: RelayFeedVisit,
) : ViewModel(), NoteRowActions {

    companion object {
        private const val TAG = "RelaysFeed"
        /** Global's kinds that draw as a card here: notes and reposts. */
        val KINDS = listOf(1, 6)
        private const val LIMIT = 100
        private const val MAX_NOTES = 1500
        private const val PAGE_AHEAD = 5
        private const val LOADING_TIMEOUT_MS = 8_000L
    }

    /** How a picked relay answered, shown on its row in the picker. */
    enum class RelayStatus(val label: String?) {
        CONNECTING(null),
        OK(null),
        FAILED("Couldn't connect"),
        NEEDS_SIGN_IN("Needs sign-in"),
        REFUSED("Refused"),
    }

    private val json = Json { ignoreUnknownKeys = true }

    /** The active account's saved set; empty without an account. */
    val entry: StateFlow<RelaysFeedRelays.Entry> = combine(prefs.all, configStore.activeAccountHexPubkey) { all, hex ->
        all[hex] ?: RelaysFeedRelays.Entry()
    }.stateIn(viewModelScope, SharingStarted.Eagerly, prefs.entry(configStore.activeAccountHexPubkey.value))

    val selected: StateFlow<List<String>> = entry.map { it.selected }
        .stateIn(viewModelScope, SharingStarted.Eagerly, entry.value.selected)

    /** A relay's special feed opened from its page, while this feed still shows it. */
    val visit: StateFlow<RelayVisitedFeed?> = visits.current.stateIn(viewModelScope, SharingStarted.Eagerly, null)
    fun endVisit() = visits.end()

    /** "Your relays" for the picker: the account's 10002, own relays left out. */
    val listed: StateFlow<List<RelaysFeedRelays.Listed>> = configStore.config.map { c ->
        RelaysFeedRelays.listed(
            read = c.activeReadList,
            write = c.activeWriteList,
            own = c.desktopVaultWssURLs + listOfNotNull(c.macRelayWssURL.takeIf { it.isNotEmpty() }, c.nostrURL, c.localInboxURL),
        )
    }.stateIn(viewModelScope, SharingStarted.Eagerly, emptyList())

    private val _notes = MutableStateFlow<List<FeedNote>>(emptyList())
    val notes: StateFlow<List<FeedNote>> = _notes.asStateFlow()

    private val _isLoading = MutableStateFlow(false)
    val isLoading: StateFlow<Boolean> = _isLoading.asStateFlow()

    private val _loadingOlder = MutableStateFlow(false)
    val loadingOlder: StateFlow<Boolean> = _loadingOlder.asStateFlow()

    private val _status = MutableStateFlow<Map<String, RelayStatus>>(emptyMap())
    val status: StateFlow<Map<String, RelayStatus>> = _status.asStateFlow()

    /** The trust shield is off: the empty state says "Nothing came back" rather than naming the Web of Trust. */
    val showsEveryone: StateFlow<Boolean> = configStore.config.map { it.globalShowsEveryone }
        .stateIn(viewModelScope, SharingStarted.Eagerly, configStore.config.value.globalShowsEveryone)

    private val _showPicker = MutableStateFlow(false)
    val showPicker: StateFlow<Boolean> = _showPicker.asStateFlow()

    val profiles = nostrService.profiles
    val likedEventIds = feedService.likedEventIds
    val repostedEventIds = feedService.repostedEventIds

    /** Quoted notes found on the picked relays, by identifier. */
    private val _quoted = MutableStateFlow<Map<String, FeedNote>>(emptyMap())
    val quoted: StateFlow<Map<String, FeedNote>> = _quoted.asStateFlow()

    private val lock = Any()
    private val seen = HashSet<String>()
    private val askedQuotes = HashSet<String>()
    @Volatile private var generation = 0
    private val clients = mutableListOf<WebSocketClient>()
    private val jobs = mutableListOf<Job>()
    private val pageClients = mutableListOf<WebSocketClient>()
    private val pageJobs = mutableListOf<Job>()
    private var older = OlderPages()
    private var reading: List<String> = emptyList()
    /** Who may show, from [FeedService.globalTrustSet] at start; null is everyone. */
    @Volatile private var trust: Set<String>? = null
    private val active = MutableStateFlow(false)
    /** The picker opened by itself once per account with nothing picked. */
    private val autoOpened = HashSet<String>()

    init {
        viewModelScope.launch {
            combine(
                active,
                selected,
                configStore.activeAccountHexPubkey,
                // The trust gate changed: the web grew, or the shield flipped.
                feedService.wotPubkeys.map { it.size }.distinctUntilChanged(),
                configStore.config.map { it.globalShowsEveryone }.distinctUntilChanged(),
            ) { on, urls, hex, webSize, everyone -> Gate(on, urls, hex, webSize, everyone) }
                .distinctUntilChanged().collect { gate ->
                    if (gate.on && gate.urls.isEmpty() && gate.hex.isNotEmpty() && autoOpened.add(gate.hex)) _showPicker.value = true
                    if (gate.on) start(gate.urls, force = gate.trustKey != shownTrustKey) else stop()
                    shownTrustKey = gate.trustKey
                }
        }
        // A post from this feed's composer, once a picked relay took it.
        viewModelScope.launch {
            RelaysFeedPosted.posts.collect { (note, relays) ->
                if (relays.any { it in reading }) insert(note, generation)
            }
        }
    }

    private data class Gate(val on: Boolean, val urls: List<String>, val hex: String, val webSize: Int, val everyone: Boolean) {
        val trustKey get() = Triple(hex, webSize, everyone)
    }
    private var shownTrustKey: Triple<String, Int, Boolean>? = null

    /** The app-wide shield, also shown in this feed's top bar. */
    val globalShowsEveryone: StateFlow<Boolean> = configStore.config.map { it.globalShowsEveryone }
        .stateIn(viewModelScope, SharingStarted.Eagerly, configStore.config.value.globalShowsEveryone)

    fun setActive(on: Boolean) { active.value = on }

    fun openPicker() { _showPicker.value = true }
    fun closePicker() { _showPicker.value = false }

    /** Done in the picker: saves the set and reloads the feed. */
    fun save(next: RelaysFeedRelays.Entry) {
        prefs.save(configStore.activeAccountHexPubkey.value, next)
        _showPicker.value = false
    }

    /** Pull to refresh, and Retry on the empty state. */
    fun reload() = start(selected.value, force = true)

    private fun start(urls: List<String>, force: Boolean = false) {
        if (!force && urls == reading && clients.isNotEmpty()) return
        if (!force && resume(urls)) return
        stop()
        paused = null
        reading = urls
        trust = feedService.globalTrustSet()
        val gen = synchronized(lock) {
            generation += 1
            seen.clear()
            askedQuotes.clear()
            older = OlderPages()
            generation
        }
        _notes.value = emptyList()
        _quoted.value = emptyMap()
        _status.value = urls.associateWith { RelayStatus.CONNECTING }
        if (urls.isEmpty()) {
            _isLoading.value = false
            return
        }
        _isLoading.value = true
        val subId = "relays-${System.currentTimeMillis().toString(36)}"
        val req = reqFrame(subId, filter(until = null))
        for (url in urls) open(url, req, subId, gen, older = false, clients, jobs)
        jobs += viewModelScope.launch {
            delay(LOADING_TIMEOUT_MS)
            if (gen == generation) _isLoading.value = false
            // Still waiting by now: the relay isn't answering.
            _status.value = _status.value.mapValues { (_, s) -> if (s == RelayStatus.CONNECTING) RelayStatus.FAILED else s }
        }
    }

    /**
     * Back from a thread, a profile or a reply with the same relays: the notes (and so the scroll position) stay, and the
     * sockets reopen into the same list, where [insert] skips what it already has. Before, every return started over.
     */
    private fun resume(urls: List<String>): Boolean {
        if (urls.isEmpty() || urls != paused || _notes.value.isEmpty()) return false
        paused = null
        reading = urls
        _status.value = urls.associateWith { RelayStatus.CONNECTING }
        val subId = "relays-${System.currentTimeMillis().toString(36)}"
        val req = reqFrame(subId, filter(until = null))
        val gen = generation
        for (url in urls) open(url, req, subId, gen, older = false, clients, jobs)
        jobs += viewModelScope.launch {
            delay(LOADING_TIMEOUT_MS)
            _status.value = _status.value.mapValues { (_, s) -> if (s == RelayStatus.CONNECTING) RelayStatus.FAILED else s }
        }
        return true
    }

    /** What was showing when the feed last went off screen; null once something else starts. */
    private var paused: List<String>? = null

    private fun stop() {
        paused = reading.takeIf { it.isNotEmpty() }
        jobs.forEach { it.cancel() }
        jobs.clear()
        clients.forEach { it.disconnect() }
        clients.clear()
        stopPage()
        reading = emptyList()
    }

    private fun stopPage() {
        pageJobs.forEach { it.cancel() }
        pageJobs.clear()
        pageClients.forEach { it.disconnect() }
        pageClients.clear()
        _loadingOlder.value = false
    }

    private fun filter(until: Long?, ids: List<String>? = null): JsonObject = buildJsonObject {
        if (ids != null) {
            putJsonArray("ids") { ids.forEach { add(JsonPrimitive(it)) } }
        } else {
            putJsonArray("kinds") { KINDS.forEach { add(JsonPrimitive(it)) } }
            put("limit", LIMIT)
        }
        if (until != null) put("until", until)
    }

    private fun reqFrame(subId: String, filter: JsonObject): String = buildJsonArray {
        add(JsonPrimitive("REQ"))
        add(JsonPrimitive(subId))
        add(filter)
    }.toString()

    /**
     * One socket to [url], sending [req] on each connect. The main read
     * stays open after EOSE for live posts; an older page or quote lookup
     * is closed by its caller.
     */
    private fun open(
        url: String,
        req: String,
        subId: String,
        gen: Int,
        older: Boolean,
        into: MutableList<WebSocketClient>,
        jobsInto: MutableList<Job>,
        onEnd: (() -> Unit)? = null,
        onEvent: ((JsonObject) -> Unit)? = null,
        onHidden: ((FeedNote) -> Unit)? = null,
    ) {
        val client = WebSocketClient(url, viewModelScope, answersAuth = true)
        into += client
        jobsInto += viewModelScope.launch(Dispatchers.Default) {
            client.messages.collect { raw ->
                if (gen != generation) return@collect
                val array = try {
                    json.parseToJsonElement(raw) as? JsonArray
                } catch (e: Exception) {
                    null
                } ?: return@collect
                if (array.size < 2 || (array[1] as? JsonPrimitive)?.contentOrNull != subId) return@collect
                when ((array[0] as? JsonPrimitive)?.contentOrNull) {
                    "EOSE" -> {
                        if (!older && onEvent == null) {
                            mark(url, RelayStatus.OK)
                            _isLoading.value = false
                        }
                        onEnd?.invoke()
                    }
                    "CLOSED" -> {
                        if (!older && onEvent == null) {
                            val reason = (array.getOrNull(2) as? JsonPrimitive)?.contentOrNull.orEmpty()
                            mark(url, if (reason.startsWith("auth-required")) RelayStatus.NEEDS_SIGN_IN else RelayStatus.REFUSED)
                        }
                        onEnd?.invoke()
                    }
                    "EVENT" -> {
                        val event = array.getOrNull(2) as? JsonObject ?: return@collect
                        if (onEvent != null) { onEvent(event); return@collect }
                        val note = parseNote(event, onHidden = onHidden) ?: return@collect
                        if (insert(note, gen) && older) synchronized(lock) { olderAdded += 1 }
                    }
                }
            }
        }
        jobsInto += viewModelScope.launch {
            client.connectionState.collect { state ->
                when (state) {
                    WebSocketClient.ConnectionState.CONNECTED -> client.send(req)
                    WebSocketClient.ConnectionState.RECONNECTING ->
                        if (!older && onEvent == null && _status.value[url] == RelayStatus.CONNECTING) mark(url, RelayStatus.FAILED)
                    else -> Unit
                }
            }
        }
        client.connect()
    }

    private fun mark(url: String, status: RelayStatus) {
        val current = _status.value
        if (url !in current) return
        // Posts in and then a drop: still a working relay, it redials.
        if (status == RelayStatus.FAILED && current[url] == RelayStatus.OK) return
        _status.value = current + (url to status)
    }

    @Volatile private var olderAdded = 0

    /** Call as each row shows; near the end, the next older page. */
    fun rowAppeared(noteId: String) {
        val list = _notes.value
        val index = list.indexOfLast { it.id == noteId }
        if (index < 0 || index < list.size - PAGE_AHEAD) return
        loadOlder()
    }

    private fun loadOlder() {
        val oldest = _notes.value.lastOrNull() ?: return
        if (_loadingOlder.value || older.reached || reading.isEmpty()) return
        val until = older.until(oldest.createdAt.time / 1000) - 1
        val gen = generation
        _loadingOlder.value = true
        olderAdded = 0
        val subId = "relays-older-${System.currentTimeMillis().toString(36)}"
        val req = reqFrame(subId, filter(until = until))
        val asked = reading.toSet()
        val pending = HashSet(asked)
        // Each relay's oldest post of this page that isn't shown here.
        val hidden = HashMap<String, Long>()
        var over = false
        fun finish() {
            val again = synchronized(lock) {
                if (gen != generation || over) return
                over = true
                older.pageDone(olderAdded, answered = asked.size - pending.size, asked = asked.size, hiddenOldest = hidden.values.toList())
            }
            viewModelScope.launch {
                if (gen != generation) return@launch
                stopPage()
                if (again) loadOlder()
            }
        }
        for (url in reading) {
            open(url, req, subId, gen, older = true, pageClients, pageJobs, onEnd = {
                val done = synchronized(lock) { pending.remove(url); pending.isEmpty() }
                if (done) finish()
            }, onHidden = { note ->
                val at = note.createdAt.time / 1000
                if (at <= until) synchronized(lock) { hidden[url] = minOf(at, hidden[url] ?: at) }
            })
        }
        pageJobs += viewModelScope.launch {
            delay(LOADING_TIMEOUT_MS)
            finish()
        }
    }

    /**
     * Quoted notes asked of the picked relays only (§2d). One lookup for the
     * hex ids not asked yet; a quote not found there keeps the row's "note
     * not found" placeholder.
     */
    fun fetchQuoted(identifiers: List<String>) {
        val ids = synchronized(lock) {
            identifiers.filter { id -> id.length == 64 && id.all { it in '0'..'9' || it in 'a'..'f' } && askedQuotes.add(id) }
        }
        if (ids.isEmpty() || reading.isEmpty()) return
        val gen = generation
        val subId = "relays-quote-${System.nanoTime().toString(36)}"
        val req = reqFrame(subId, filter(until = null, ids = ids.take(LIMIT)))
        val lookupClients = mutableListOf<WebSocketClient>()
        val lookupJobs = mutableListOf<Job>()
        val pending = HashSet(reading)
        fun close() {
            lookupJobs.forEach { it.cancel() }
            lookupClients.forEach { it.disconnect() }
        }
        for (url in reading) {
            open(url, req, subId, gen, older = true, lookupClients, lookupJobs,
                onEnd = {
                    val done = synchronized(lock) { pending.remove(url); pending.isEmpty() }
                    if (done) viewModelScope.launch { close() }
                },
                onEvent = { event ->
                    val note = parseNote(event, quote = true) ?: return@open
                    if (note.id in ids) _quoted.value = _quoted.value + (note.id to note)
                },
            )
        }
        viewModelScope.launch {
            delay(LOADING_TIMEOUT_MS)
            close()
        }
    }

    /**
     * Only signed, wanted events: a relay can send anything under any author. [onHidden] gets the signed
     * ones of our kinds that aren't shown here (trust, replies, blocks, muted words, spam).
     */
    private fun parseNote(event: JsonObject, quote: Boolean = false, onHidden: ((FeedNote) -> Unit)? = null): FeedNote? = try {
        val id = event["id"]?.jsonPrimitive?.contentOrNull
        val pubkey = event["pubkey"]?.jsonPrimitive?.contentOrNull
        val content = event["content"]?.jsonPrimitive?.contentOrNull
        val createdAt = event["created_at"]?.jsonPrimitive?.longOrNull
        val kind = event["kind"]?.jsonPrimitive?.contentOrNull?.toIntOrNull()
        val tags = event["tags"]?.jsonArray?.map { t -> t.jsonArray.map { it.jsonPrimitive.contentOrNull.orEmpty() } }
        if (id == null || pubkey == null || content == null || createdAt == null || kind == null || tags == null) {
            null
        } else if (!quote && kind !in KINDS) {
            null
        } else {
            val note = FeedNote.fromEvent(id, pubkey, content, tags, createdAt, kind)
            val blocked = feedService.blockedHexForActiveAccount()
            val shown = admits(note, quote) &&
                !FeedFilterEngine.involvesBlocked(note, blocked) { ref -> feedService.findNote(ref)?.pubkey } &&
                !FeedFilterEngine.mutedFor(note, configStore.config.value.muteRulesForActiveAccount(), setOf(nostrService.activeHexPubkey))
            when {
                !shown && onHidden == null -> null
                !VerifiedEvents.verify(event) -> null
                shown -> note
                else -> { onHidden?.invoke(note); null }
            }
        }
    } catch (e: Exception) {
        Log.w(TAG, "unusable event: ${e.message}")
        null
    }

    /**
     * Posts as Global shows them: top level only, no spam, and a repost only
     * when it carries the original (a bare one would need a lookup elsewhere).
     */
    private fun admits(note: FeedNote, quote: Boolean): Boolean {
        if (quote) return true
        if (note.isReply || note.isBareRepost) return false
        // Judged on the signer, a repost's reposter, as Global does.
        val author = note.repostedBy ?: note.pubkey
        val gate = trust
        if (gate != null && author !in gate && author != nostrService.activeHexPubkey) return false
        return !FeedNote.isNoiseOrSpam(note.content, note.tags)
    }

    /** True when the post was new and went in. */
    private fun insert(note: FeedNote, gen: Int): Boolean {
        synchronized(lock) {
            if (gen != generation || !seen.add(note.id)) return false
            val list = (_notes.value + note).sortedWith(
                compareByDescending<FeedNote> { it.createdAt.time }.thenByDescending { it.id },
            ).take(MAX_NOTES)
            _notes.value = list
            _isLoading.value = false
        }
        nostrService.fetchMissingProfiles(listOf(note.pubkey))
        return true
    }

    override fun onCleared() {
        stop()
        super.onCleared()
    }

    // ── Row actions (same services as the hashtag feeds) ────────────

    override val avatarMenu = com.nostrvault.ui.components.avatarMenuActions(feedService, ::isOwnNote)

    override fun isOwnNote(pubkey: String): Boolean = pubkey == nostrService.activeHexPubkey

    override fun quotedNoteFor(identifier: String): FeedNote? =
        _quoted.value[identifier] ?: feedService.quotedNoteFor(identifier)

    /** Reactions and reposts keep today's path (§2f Q1). */
    override fun likeNote(noteId: String) {
        viewModelScope.launch { feedService.likeNote(noteId) }
    }

    override fun repostNote(noteId: String) = pendingPostManager.startRepost(noteId, feedService)

    override val defaultZapSats: Int
        get() = com.nostrvault.ui.components.quickZapSats(configStore.config.value.defaultZapAmount)

    override fun zapNote(noteId: String, notePubkey: String, amount: Int, comment: String) {
        val sats = amount.coerceAtLeast(1)
        viewModelScope.launch {
            notificationManager.zapping(com.nostrvault.ui.screens.feed.zapRecipientName(nostrService.profiles.value, notePubkey), sats) {
                zapSendService.zapNote(noteId, notePubkey, sats, message = comment)
            }.onSuccess { ZapFlight.launch(noteId) }
        }
    }

    /** Rows are not in the feed's note list; thread and compose screens look notes up there. */
    fun cacheNote(note: FeedNote) = feedService.cacheNote(note)
}
