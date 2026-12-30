package com.nostrvault.service.groups

import android.content.Context
import android.content.SharedPreferences
import android.util.Log
import com.nostrvault.BuildConfig
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.groups.GroupAdminFrames
import com.nostrvault.data.model.groups.GroupFrames
import com.nostrvault.data.model.groups.GroupInfo
import com.nostrvault.data.model.groups.GroupKinds
import com.nostrvault.data.model.groups.GroupList10009
import com.nostrvault.data.model.groups.GroupMember
import com.nostrvault.data.model.groups.GroupMessage
import com.nostrvault.data.model.MessageReaction
import com.nostrvault.data.model.MessageReactions
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.groups.GroupSend
import com.nostrvault.data.model.groups.GroupTimeline
import com.nostrvault.data.model.groups.GroupVoice
import com.nostrvault.data.model.groups.GroupVoiceSupport
import com.nostrvault.data.model.groups.GroupWireEvent
import com.nostrvault.data.model.groups.RelayPageInfo
import com.nostrvault.data.remote.LookupSocketPool
import com.nostrvault.data.remote.RelayConnection
import com.nostrvault.data.remote.WebSocketClient
import com.nostrvault.relay.HavenBridge
import com.nostrvault.service.NostrService
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray
import java.io.File
import javax.inject.Inject
import javax.inject.Singleton

/**
 * NIP-29 groups for the active account (groups rebuild D2,
 * RESEARCH/NV_GROUPS_REBUILD_PLAN_2026_12_03.md): which groups it is in, their
 * names, members and messages, and one socket per group relay.
 *
 * - Which groups: the account's kind 10009, read from its own relays, plus
 *   joins and leaves made here until the list catches up. The last rows shown
 *   are saved, so they appear before the network answers.
 * - Connects at launch ([start], next to `dmService.startIfNeeded()`) and on
 *   account switch, not when a screen opens.
 * - Every send, join and leave ends in a state the screen can show
 *   (GroupSending.kt). Nothing is dropped silently.
 * - Group events stay here: they never reach the mesh, the Vault or the blast queue.
 *
 * All state lives on [main]. Apple twin: Services/Groups/GroupService.swift.
 */
@Singleton
class GroupService internal constructor(
    internal val prefs: SharedPreferences,
    internal val configStore: ConfigStore,
    internal val nostrService: NostrService?,
    internal val main: CoroutineDispatcher,
    private val io: CoroutineDispatcher,
    /** How long a group frame waits for others to share its Main hop (see [GroupSocket]); 0 in tests. */
    private val frameBatchMs: Long = 0,
    private val testRelayFlag: () -> Boolean,
) {
    @Inject constructor(
        @ApplicationContext context: Context,
        configStore: ConfigStore,
        nostrService: NostrService,
    ) : this(
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE), configStore, nostrService,
        Dispatchers.Main.immediate, Dispatchers.IO, FRAME_BATCH_MS,
        { BuildConfig.DEBUG && File(context.filesDir, TEST_RELAY_FLAG).exists() },
    )

    data class GroupState(
        val messages: List<GroupMessage> = emptyList(),
        val info: GroupInfo? = null,
        val admins: List<GroupMember>? = null,
        /** Null until the relay sends a 39002; a relay may hide it ("Members hidden by the relay"). */
        val members: List<GroupMember>? = null,
        /** The history REQ answered EOSE. */
        val loaded: Boolean = false,
        val metadataLoaded: Boolean = false,
        /** Why the relay won't show this group (its CLOSED reason), shown on the row. */
        val problem: String? = null,
        /** [problem] is about the chat only: its details may still be readable (a relay that keeps the chat for members). */
        val chatProblem: Boolean = false,
        /** The voice room its relay-signed 39000 announces (group audio G4); null until one arrived. */
        val voice: GroupVoiceSupport? = null,
        /** Who the relay says is live in the voice room (its 39004); null until one arrived. */
        val live: List<String>? = null,
        /** Reactions to its messages (kind 7 with its `h`), keyed by the kind 9 they name. */
        val reactions: List<MessageReaction> = emptyList(),
    )

    /** A message of ours that hasn't come back from the relay yet. */
    data class Outgoing(
        val id: String,
        val ref: GroupRef,
        val text: String,
        val createdAt: Long,
        val frame: String,
        val state: GroupSend.State,
        /** The tags it went out with past the group's own (a reply's `q`), so the bubble it settles into keeps them. */
        val extraTags: List<List<String>> = emptyList(),
    )

    internal enum class SubRole { CONTENT, METADATA, JOIN_WATCH, REQUEST_WATCH, OLDER, OLDER_REACTIONS }
    internal data class Sub(val ref: GroupRef, val role: SubRole)

    internal val scope = CoroutineScope(SupervisorJob() + main)

    init { com.nostrvault.service.MainStallWatch.start() } // debug builds: the main-thread stall bench (LoadTiming)

    private val _entries = MutableStateFlow<List<GroupList10009.Entry>>(emptyList())
    val entries: StateFlow<List<GroupList10009.Entry>> = _entries.asStateFlow()
    internal val _states = MutableStateFlow<Map<GroupRef, GroupState>>(emptyMap())
    val states: StateFlow<Map<GroupRef, GroupState>> = _states.asStateFlow()
    internal val _outgoing = MutableStateFlow<Map<String, Outgoing>>(emptyMap())
    val outgoing: StateFlow<Map<String, Outgoing>> = _outgoing.asStateFlow()

    /** Every change to [outgoing] goes through here, so what isn't sent yet is on the device too ([GroupUnsentStore]). */
    internal fun setOutgoing(next: Map<String, Outgoing>) {
        _outgoing.value = next
        GroupUnsentStore.save(prefs, account, next.values)
    }
    private val _relayStates = MutableStateFlow<Map<String, WebSocketClient.ConnectionState>>(emptyMap())
    val relayStates: StateFlow<Map<String, WebSocketClient.ConnectionState>> = _relayStates.asStateFlow()
    /** The 10009 read finished (found or not) for this account. */
    // Room for a whole frame batch (GroupSocket.MAX_BATCH): the alerts collector runs only after the batch's hop.
    private val _arrivals = MutableSharedFlow<Pair<GroupRef, GroupMessage>>(extraBufferCapacity = 512)
    /** Chat messages from others that came in live (past the history's EOSE), once each: what group alerts ring for. */
    val arrivals: SharedFlow<Pair<GroupRef, GroupMessage>> = _arrivals.asSharedFlow()

    private val _removedFrom = MutableSharedFlow<GroupRef>(extraBufferCapacity = 16)
    /** The account was taken out of a group, or the group was deleted ([GroupRemovals]); ends its voice room. */
    val removedFrom: SharedFlow<GroupRef> = _removedFrom.asSharedFlow()
    private val removals = GroupRemovals()

    private val _listLoaded = MutableStateFlow(false)
    val listLoaded: StateFlow<Boolean> = _listLoaded.asStateFlow()

    /** The account everything here belongs to. Every async step checks it. */
    internal var account = ""
        private set
    internal var generation = 0
        private set
    internal val sockets = HashMap<String, GroupSocket>()
    internal val subscriptions = HashMap<String, Sub>()
    internal val timelines = HashMap<GroupRef, GroupTimeline>()
    internal val pendingJoins = HashMap<String, GroupSending.PendingJoin>()
    internal val pendingLeaves = HashMap<String, GroupSending.PendingLeave>()
    /** Chat sends waiting for their relay's OK, by event id. */
    internal val machines = HashMap<String, GroupSend>()
    /** How many times each chat send went out, so an old deadline can't fail a retry. */
    internal val sendAttempts = HashMap<String, Int>()
    /** Relays of joins in progress: signed in to, though not in the list yet. */
    internal val joiningRelays = HashMap<String, Int>()
    /** The newest 10009 read here (the list write edits only this one: D4). */
    internal var publishedList: GroupWireEvent? = null
    private var nextSub = 0
    private var started = false
    private var switchJob: Job? = null
    /** Chat sends, joins and leaves (GroupSending.kt). */
    val sending = GroupSending(this)
    /** Reacting to messages and taking it back (GroupReacting). */
    val reacting = GroupReacting(this)
    /** Pages of a chat from before its newest messages (GroupOlder). */
    val older = GroupOlder(this)
    /** Making a group and the admin tools (GroupAdmin.kt). */
    val admin = GroupAdmin(this)
    /** The kind 10009 write (GroupList.kt). */
    internal val list = GroupList(this)
    /** Closed-group requests waiting for an admin (GroupRequests.kt). */
    val requests = GroupRequests(this)
    /** Each group relay's name, picture and what its page found (GroupRelayScreen). */
    val relayPages = RelayPageStore(prefs)
    /** Groups previewed now (a link's preview screen is open), with how many screens hold each. */
    internal val previews = HashMap<GroupRef, Int>()

    // Seams for tests.
    internal var connect: (String) -> RelayConnection = { url ->
        WebSocketClient(url, CoroutineScope(SupervisorJob() + Dispatchers.IO), answersAuth = true)
    }
    internal var verify: (String) -> Boolean = { HavenBridge.verifyEvent(it) }
    internal var readList: suspend (String) -> List<GroupWireEvent>? = { me -> fetchLists(me) }
    internal var fetchRelayKey: suspend (String) -> String? = { url ->
        withContext(io) { GroupRelayIdentity.fetch(url) { doc -> RelayPageInfo.of(doc)?.let { relayPages.remember(it, url) } } }
    }

    /** Each group relay's own key (NIP-11); "" once it answered without one. Missing = not known yet. */
    internal val relayKeys = HashMap<String, String>()
    /** Relays being asked for their key now, and when each was last asked (for the retry backoff). */
    private val askingKey = HashSet<String>()
    private val keyAskedAt = HashMap<String, Long>()
    internal var now: () -> Long = { System.currentTimeMillis() }
    /**
     * The created_at of the 39000/39001/39002 shown for each group: an older copy
     * (a re-sent REQ answered from storage) never replaces a newer one, or the
     * edit form would carry stale tags into the next full 9002 (Tom, pyramid).
     */
    private val shownAt = HashMap<Pair<GroupRef, Int>, Long>()
    /**
     * Subscriptions past EOSE: what they bring now is the relay's live answer to
     * a change, let through the gate even when its created_at is older. relay29
     * stamps the 39000 with the 9002's own created_at, so an edit from a device
     * whose clock is behind is still the newest (Tron, #3018 low 1).
     */
    internal val liveSubs = HashSet<String>()
    /** Metadata and membership events that arrived before their relay's key, by relay. */
    private val heldForKey = HashMap<String, MutableList<Pair<GroupWireEvent, Sub>>>()

    /**
     * ws:// to this device: only for the local test relay, in a debug build
     * with the `groups_test_relay` file in its files dir. Never from plain
     * DEBUG: a hostile 10009 entry could otherwise point the app at its own
     * Vault port (Tron, #2940).
     */
    val allowLoopback: Boolean get() = testRelayFlag()

    // ── Start ────────────────────────────────────────────────────────────

    /**
     * Connects the active account's groups. Safe to call often (every
     * foreground): it only redials sockets that are down, cutting any backoff.
     */
    fun start() {
        scope.launch {
            if (switchJob == null) {
                switchJob = scope.launch {
                    configStore.activeAccountHexPubkey.collect { hex -> if (started && hex != account) load(hex) }
                }
            }
            val active = configStore.activeAccountHexPubkey.value
            if (!started || active != account) {
                started = true
                load(active)
                return@launch
            }
            sockets.values.forEach { it.open() }
        }
    }

    private fun load(next: String) {
        generation++
        sending.cancelAll(ACCOUNT_CHANGED)
        machines.clear()
        sendAttempts.clear()
        joiningRelays.clear()
        relayKeys.clear()
        askingKey.clear()
        keyAskedAt.clear()
        heldForKey.clear()
        previews.clear()
        shownAt.clear()
        removals.clear()
        liveSubs.clear()
        sockets.values.forEach { it.close() }
        sockets.clear()
        subscriptions.clear()
        timelines.clear()
        older.clear()
        _states.value = emptyMap()
        _outgoing.value = emptyMap()
        _relayStates.value = emptyMap()
        publishedList = null
        _listLoaded.value = false
        account = next
        _outgoing.value = GroupUnsentStore.load(prefs, next, allowLoopback)
        _entries.value = emptyList()
        requests.load()
        if (next.isEmpty()) return
        apply(store().shown(allowLoopback))
        scope.launch { refreshList() }
    }

    /**
     * [hex] was removed from this device: its unsent messages go too. If the switch away from it hasn't reached here
     * yet, this drops the account first, so a send still running can't save its message again.
     */
    suspend fun forgetAccount(hex: String) = withContext(main) {
        if (hex.isEmpty()) return@withContext
        if (account == hex) load("")
        GroupUnsentStore.forget(prefs, hex)
        GroupRelays.forget(prefs, hex)
    }

    internal fun store(): GroupListStore = GroupListStore.load(prefs, account)
    internal fun save(store: GroupListStore) = GroupListStore.save(prefs, account, store)

    /**
     * Reads the account's newest kind 10009 from its relays and shows it, with
     * this device's joins and leaves on top. A failed read keeps the saved rows.
     */
    suspend fun refreshList() {
        val gen = generation
        val me = account
        if (me.isEmpty()) return
        val found = runCatching { readList(me) }.onFailure { if (it is CancellationException) throw it }.getOrNull()
        if (gen != generation) return
        var store = store()
        val newest = found?.let { GroupList10009.newest(it, me) }
        if (newest != null && (publishedList == null || GroupList10009.newest(listOf(newest, publishedList!!), me) == newest)) {
            val entries = list.entries(newest, store.remote(allowLoopback))
            if (gen != generation) return
            publishedList = newest
            store = store().withRemote(entries, allowLoopback)
            save(store)
        }
        apply(store.shown(allowLoopback))
        _listLoaded.value = true
        // Joins and leaves an earlier write couldn't save (relays down, signer away) try again now.
        list.write()
    }

    /** The newest few 10009s from the account's own relays and the ones this app reads and writes; null when none answered. */
    private suspend fun fetchLists(me: String): List<GroupWireEvent>? = withContext(io) {
        val ns = nostrService ?: return@withContext null
        val config = configStore.config.value
        val own = runCatching { ns.ownListRelays(me) }.onFailure { if (it is CancellationException) throw it }.getOrDefault(emptyList())
        val seen = HashSet<String>()
        val relays = (own + config.activeFeedRelays + config.activeBlastrRelays)
            .filter { it.isNotBlank() && seen.add(LookupSocketPool.relayKey(it)) }
        val filter = buildJsonObject {
            putJsonArray("kinds") { add(JsonPrimitive(GroupKinds.SIMPLE_GROUPS_LIST)) }
            putJsonArray("authors") { add(JsonPrimitive(me)) }
            put("limit", 3)
        }.toString()
        val out = java.util.Collections.synchronizedList(mutableListOf<GroupWireEvent>())
        var answered = 0
        coroutineScope {
            relays.map { url ->
                async {
                    val outcome = runCatching {
                        ns.lookupPool.query(url, "g10009-" + java.util.UUID.randomUUID().toString().take(8), listOf(filter), LIST_TIMEOUT_MS) { msg ->
                            val arr = runCatching { Json.parseToJsonElement(msg) as? JsonArray }.getOrNull() ?: return@query
                            val obj = arr.getOrNull(2) as? JsonObject ?: return@query
                            if ((arr.getOrNull(0) as? JsonPrimitive)?.content != "EVENT") return@query
                            val ev = GroupWireEvent.fromJson(obj) ?: return@query
                            if (ev.kind == GroupKinds.SIMPLE_GROUPS_LIST && ev.pubkey == me && verify(obj.toString())) out += ev
                        }
                    }.onFailure { if (it is CancellationException) throw it }.getOrNull()
                    outcome == LookupSocketPool.Outcome.EOSE
                }
            }.awaitAll().also { answered = it.count { ok -> ok } }
        }
        if (answered == 0 && out.isEmpty()) null else out.toList()
    }

    // ── Rows and sockets ─────────────────────────────────────────────────

    /** Shows [next], saves it, and opens or closes subscriptions to match. */
    internal fun apply(next: List<GroupList10009.Entry>) {
        _entries.value = next
        save(store().copy(shownTags = GroupList10009.tags(next)))
        val wanted = next.map { it.ref }.toSet()
        val kept = pendingJoins.values.map { it.ref }.toSet() + previews.keys + requests.refs()
        for ((id, sub) in subscriptions.toMap()) {
            if (sub.role == SubRole.JOIN_WATCH || sub.role == SubRole.REQUEST_WATCH || sub.ref in wanted || sub.ref in kept) continue
            sockets[sub.ref.relayUrl]?.unsubscribe(id)
            subscriptions.remove(id)
            liveSubs -= id
            timelines.remove(sub.ref)
            older.forget(sub.ref)
            _states.value = _states.value - sub.ref
        }
        wanted.forEach { watch(it, content = true) }
        previews.keys.toList().forEach(::followPageChat)
        closeIdleSockets()
        updateRelayKeys()
    }

    /** Opens the metadata (and, for a group we're in, the content) REQs for [ref]. */
    internal fun watch(ref: GroupRef, content: Boolean) {
        val socket = socket(ref.relayUrl)
        if (ref !in _states.value) _states.value = _states.value + (ref to GroupState())
        if (subscriptions.values.none { it.ref == ref && it.role == SubRole.METADATA }) {
            val id = subId("gm")
            subscriptions[id] = Sub(ref, SubRole.METADATA)
            socket.subscribe(id, GroupFrames.metadataFilters(ref))
        }
        if (content && subscriptions.values.none { it.ref == ref && it.role == SubRole.CONTENT }) {
            val id = subId("gc")
            subscriptions[id] = Sub(ref, SubRole.CONTENT)
            socket.subscribe(id, listOf(GroupFrames.contentFilter(ref), GroupFrames.reactionFilter(ref), GroupRemovals.filter(ref)))
        }
        socket.open()
    }

    /** Asks for [ref] again from scratch: after a join, the relay answers REQs it refused before. */
    internal fun reopen(ref: GroupRef) {
        for ((id, sub) in subscriptions.toMap()) {
            if (sub.ref != ref || sub.role == SubRole.JOIN_WATCH || sub.role == SubRole.REQUEST_WATCH) continue
            sockets[ref.relayUrl]?.unsubscribe(id)
            subscriptions.remove(id)
            liveSubs -= id
        }
        older.forget(ref)
        update(ref) { it.copy(problem = null) }
        watch(ref, content = true)
    }

    internal fun subId(prefix: String): String = "$prefix-${++nextSub}"

    internal fun socket(url: String): GroupSocket = sockets.getOrPut(url) {
        val gen = generation
        learnRelayKey(url)
        GroupSocket(url, scope, main, io, connect, verify, frameBatchMs).also { s ->
            s.onFrames = { frames -> if (gen == generation) handleBatch(frames, s) }
            s.onState = { state ->
                if (gen == generation) {
                    _relayStates.value = _relayStates.value + (url to state)
                    if (state == WebSocketClient.ConnectionState.CONNECTED) learnRelayKey(url)
                    // A reconnect re-sends the REQs: stored copies come again before a new EOSE.
                    if (state != WebSocketClient.ConnectionState.CONNECTED) {
                        liveSubs.removeAll { subscriptions[it]?.ref?.relayUrl == url }
                        older.lineDropped(url)
                    }
                }
            }
        }
    }

    internal fun closeIdleSockets() {
        for ((url, s) in sockets.toMap()) {
            val busy = s.hasSubscriptions || joiningRelays.containsKey(url) ||
                _outgoing.value.values.any { it.ref.relayUrl == url && it.state == GroupSend.State.Sending } ||
                pendingLeaves.values.any { it.ref.relayUrl == url }
            if (busy) continue
            s.close()
            sockets.remove(url)
            _relayStates.value = _relayStates.value - url
        }
    }

    /** The relays RelayAuthResponder may sign in to for groups: those of the rows and of joins in progress. */
    internal fun updateRelayKeys() {
        // A request waiting for an admin was a Join tap too; a group only previewed is never signed in to.
        GroupRelayKeys.set(_entries.value.map { it.ref.relayUrl } + joiningRelays.keys + requests.refs().map { it.relayUrl }, account)
    }

    internal fun update(ref: GroupRef, change: (GroupState) -> GroupState) {
        batchStates?.let { m ->
            val now = m[ref] ?: return
            m[ref] = change(now)
            batchChanged = true
            return
        }
        val now = _states.value[ref] ?: return
        _states.value = _states.value + (ref to change(now))
    }

    // ── Frames ───────────────────────────────────────────────────────────

    /**
     * A frame counts only for subscriptions opened on the socket it came in
     * on: subscription ids are guessable, so another group relay must not be
     * able to answer for this one (Tron, #2946 must-fix 1).
     */
    private fun subFor(id: String, socket: GroupSocket): Sub? =
        subscriptions[id]?.takeIf { it.ref.relayUrl == socket.url }

    /**
     * The groups whose timeline took messages in the batch being handled:
     * their `messages` list is copied into [_states] once, when the batch
     * ends, not once per message (a history of n messages copied n times).
     * Main only, like the rest of the state.
     */
    private val batchTimelines = LinkedHashSet<GroupRef>()
    /** Reactions the batch brought, per group, folded in one pass ([foldBatchReactions]) instead of one list copy each. */
    private val batchReactions = LinkedHashMap<GroupRef, MutableList<MessageReaction>>()
    private var inBatch = false

    /**
     * The state map a batch changes, published to [_states] once when the
     * batch ends: each write ran every `states` collector on Main (unread
     * marks, the inbox) once per frame. Null outside a batch.
     */
    private var batchStates: LinkedHashMap<GroupRef, GroupState>? = null
    private var batchChanged = false

    /** The group states as they stand, mid-batch included. */
    private fun stateOf(ref: GroupRef): GroupState? = (batchStates ?: _states.value)[ref]

    /** The batch's reactions into its state map, before anything reads or removes reactions. */
    private fun foldBatchReactions() {
        if (batchReactions.isEmpty()) return
        val pending = batchReactions.toList()
        batchReactions.clear()
        for ((ref, list) in pending) {
            update(ref) { s -> MessageReactions.addAll(s.reactions, list).let { if (it === s.reactions) s else s.copy(reactions = it) } }
        }
    }

    private fun publishBatchStates() {
        foldBatchReactions()
        val m = batchStates ?: return
        if (batchChanged) _states.value = LinkedHashMap(m)
        batchChanged = false
    }

    /**
     * Runs [block], which reads or writes [_states] itself (the list, joins,
     * sends), on the published map: the batch so far goes out first, and the
     * batch carries on from what [block] left.
     */
    private fun outsideBatch(block: () -> Unit) {
        if (batchStates == null) return block()
        publishBatchStates()
        batchStates = null
        try { block() } finally { batchStates = LinkedHashMap(_states.value) }
    }

    private fun handleBatch(frames: List<GroupSocket.Frame>, socket: GroupSocket) {
        inBatch = true
        batchStates = LinkedHashMap(_states.value)
        batchChanged = false
        try {
            frames.forEach { handle(it, socket) }
        } finally {
            inBatch = false
            val touched = batchTimelines.toList()
            batchTimelines.clear()
            for (ref in touched) timelines[ref]?.let { t -> update(ref) { it.copy(messages = t.messages) } }
            publishBatchStates()
            batchStates = null
        }
    }

    private fun handle(frame: GroupSocket.Frame, socket: GroupSocket) {
        when (frame) {
            is GroupSocket.Frame.Event -> subFor(frame.subscription, socket)?.let { receive(frame.event, it, live = frame.subscription in liveSubs) }
            is GroupSocket.Frame.Eose -> {
                val sub = subFor(frame.subscription, socket) ?: return
                if (sub.role == SubRole.OLDER || sub.role == SubRole.OLDER_REACTIONS) return older.ended(sub, frame.subscription)
                liveSubs += frame.subscription
                if (sub.role == SubRole.CONTENT) {
                    update(sub.ref) { it.copy(loaded = true) }
                    outsideBatch { older.liveEnded(sub.ref) }
                }
                if (sub.role == SubRole.METADATA) {
                    update(sub.ref) { it.copy(metadataLoaded = true) }
                    // A private or closed group still in the public list moves to its encrypted half.
                    if (_listLoaded.value) outsideBatch { list.write() }
                }
            }
            is GroupSocket.Frame.Answer -> when (val a = frame.answer) {
                is GroupFrames.Answer.Closed -> {
                    val sub = subFor(a.subscription, socket) ?: return
                    if (sub.role == SubRole.JOIN_WATCH || sub.role == SubRole.REQUEST_WATCH) return
                    val auth = GroupFrames.isAuthRequired(a.message)
                    if (auth && socket.awaitsAuthRetry(a.subscription)) return
                    if (sub.role == SubRole.OLDER || sub.role == SubRole.OLDER_REACTIONS) return older.refused(sub, a.subscription)
                    update(sub.ref) { it.copy(problem = if (auth) asksToSignIn(sub.ref) else GroupFrames.reason(a.message), chatProblem = sub.role == SubRole.CONTENT) }
                }
                is GroupFrames.Answer.Ok -> outsideBatch { sending.answered(a, socket) }
            }
        }
    }

    private fun receive(event: GroupWireEvent, sub: Sub, live: Boolean = false) {
        val ref = sub.ref
        if (event.kind in RELAY_SIGNED) {
            val key = relayKeys[ref.relayUrl]
            if (key == null) {
                val held = heldForKey.getOrPut(ref.relayUrl) { mutableListOf() }
                if (held.size < MAX_HELD) held += event to sub
                return
            }
            if (!signedByRelay(event, ref, key)) return
            if (event.kind in REPLACEABLE && !newest(ref, event, live)) return
        }
        when (event.kind) {
            GroupKinds.CHAT -> {
                if (sub.role != SubRole.CONTENT && sub.role != SubRole.OLDER) return
                val message = GroupMessage.from(event, ref, account) ?: return
                val isNew = insert(ref, message)
                if (sub.role == SubRole.OLDER) older.got(ref, message.id, message.createdAt, isNew)
                else older.live(ref, message.id, message.createdAt)
                if (isNew && live && !message.isFromMe && isMember(ref)) _arrivals.tryEmit(ref to message)
                if (event.id in _outgoing.value) setOutgoing(_outgoing.value - event.id)
            }
            GroupReacting.DELETE_KIND -> {
                if (sub.role != SubRole.CONTENT || event.firstTagValue("h") != ref.groupId) return
                val ids = event.tags.filter { it.size >= 2 && it[0] == "e" }.map { it[1].lowercase() }
                foldBatchReactions() // a take-back applies after the reactions that came before it
                update(ref) { s -> MessageReactions.remove(s.reactions, event.pubkey, ids).let { if (it === s.reactions) s else s.copy(reactions = it) } }
            }
            GroupAdminFrames.DELETE_EVENT -> {
                if (sub.role != SubRole.CONTENT || event.firstTagValue("h") != ref.groupId) return
                // Only the relay or an admin it listed (relay-signed 39001) deletes for everyone.
                val key = relayKeys[ref.relayUrl]
                val byAdmin = (!key.isNullOrEmpty() && event.pubkey == key) ||
                    GroupAdminFrames.isAdmin(stateOf(ref)?.admins, event.pubkey)
                if (!byAdmin) return
                val timeline = timelines[ref] ?: return
                val gone = event.tags.filter { it.size >= 2 && it[0] == "e" }.count { timeline.remove(it[1].lowercase()) }
                if (gone > 0) update(ref) { it.copy(messages = timeline.messages) }
            }
            MessageReactions.KIND -> {
                if ((sub.role != SubRole.CONTENT && sub.role != SubRole.OLDER_REACTIONS) || event.firstTagValue("h") != ref.groupId) return
                val reaction = MessageReactions.from(event.kind, event.id, event.pubkey, event.content, event.tags, event.createdAt) ?: return
                if (batchStates != null) batchReactions.getOrPut(ref) { mutableListOf() } += reaction
                else update(ref) { s -> MessageReactions.add(s.reactions, reaction).let { if (it === s.reactions) s else s.copy(reactions = it) } }
            }
            GroupKinds.METADATA -> {
                GroupInfo.from(event, ref)?.let { info -> update(ref) { it.copy(info = info) } }
                if (ref in previews) outsideBatch { followPageChat(ref) }
                GroupVoice.support(event, ref, relayKeys[ref.relayUrl])?.let { v -> update(ref) { it.copy(voice = v) } }
                if (_listLoaded.value) outsideBatch { list.detailsSeen(ref) }
            }
            GroupVoice.PARTICIPANTS_KIND ->
                GroupVoice.participants(event, ref, relayKeys[ref.relayUrl])?.let { p -> update(ref) { it.copy(live = p) } }
            GroupKinds.ADMINS -> GroupMember.list(event, ref)?.let { list -> update(ref) { it.copy(admins = list) } }
            GroupKinds.MEMBERS -> {
                GroupMember.list(event, ref)?.let { list ->
                    val dropped = GroupRemovals.dropsMember(account, before = stateOf(ref)?.members, after = list)
                    update(ref) { it.copy(members = list) }
                    if (dropped) _removedFrom.tryEmit(ref)
                }
                outsideBatch {
                    sending.confirmJoins(event, ref)
                    requests.confirm(event, ref)
                }
            }
            GroupKinds.REMOVE_USER, GroupRemovals.DELETE_GROUP -> {
                if (sub.role != SubRole.CONTENT) return
                val state = stateOf(ref) ?: return
                val ends = GroupRemovals.endsMembership(event, ref, account, state.admins, relayKeys[ref.relayUrl])
                if (removals.counts(event.id, state.loaded, ends)) _removedFrom.tryEmit(ref)
            }
            GroupKinds.PUT_USER -> outsideBatch {
                sending.confirmJoins(event, ref)
                requests.confirm(event, ref)
            }
        }
    }

    /** Whether [event] is at least as new as the copy of its kind shown for [ref]; records it if so. */
    private fun newest(ref: GroupRef, event: GroupWireEvent, live: Boolean): Boolean {
        val key = ref to event.kind
        val shown = shownAt[key]
        if (!live && shown != null && event.createdAt < shown) return false
        shownAt[key] = event.createdAt
        return true
    }

    /**
     * Metadata, admins and members only from the relay's own key; a "put user"
     * also from an admin that key listed. A relay that gives no key confirms
     * nothing: its joins stay "requested" and its names stay unread.
     */
    private fun signedByRelay(event: GroupWireEvent, ref: GroupRef, key: String): Boolean {
        if (key.isNotEmpty() && event.pubkey == key) return true
        if (event.kind != GroupKinds.PUT_USER) return false
        return stateOf(ref)?.admins.orEmpty().any { it.pubkey == event.pubkey }
    }

    /**
     * Asks [url] for its key, then lets through what waited for it. A relay
     * that answered is asked once per account; one that couldn't be reached is
     * asked again when its socket connects, at most once per [KEY_RETRY_MS]
     * (Tron, #2946 B: offline at launch must not mean no names for good).
     */
    internal fun learnRelayKey(url: String) {
        if (url in relayKeys || url in askingKey) return
        val last = keyAskedAt[url]
        if (last != null && now() - last < KEY_RETRY_MS) return
        askingKey += url
        keyAskedAt[url] = now()
        val gen = generation
        scope.launch {
            val key = runCatching { fetchRelayKey(url) }.onFailure { if (it is CancellationException) throw it }.getOrNull()
            if (gen != generation) return@launch
            askingKey -= url
            if (key == null) return@launch
            relayKeys[url] = key
            if (key.isEmpty()) log("group relay $url gives no key; its metadata and members aren't trusted")
            val held = heldForKey.remove(url).orEmpty()
            held.forEach { (event, sub) -> if (subscriptions.containsValue(sub)) receive(event, sub) }
            // Past MAX_HELD the rest were dropped: ask those groups again now the key is known.
            if (held.size >= MAX_HELD) _entries.value.map { it.ref }.filter { it.relayUrl == url }.forEach { reopen(it) }
        }
    }

    /** One of the account's groups (its rows). */
    fun isMember(ref: GroupRef): Boolean = _entries.value.any { it.ref == ref }

    /**
     * Reads [ref]'s name, photo, about, admins and members for its open page,
     * and the chat of a public one we're not in ([followPageChat]). Nothing is
     * signed and the relay isn't added to the sign-in list: a preview
     * publishes nothing. Returns the release, for when the page closes.
     */
    fun preview(ref: GroupRef): () -> Unit {
        if (account.isEmpty()) return {}
        val gen = generation
        previews[ref] = (previews[ref] ?: 0) + 1
        watch(ref, content = false)
        followPageChat(ref)
        var done = false
        return {
            if (!done && gen == generation) {
                done = true
                val left = (previews[ref] ?: 1) - 1
                if (left > 0) previews[ref] = left else {
                    previews.remove(ref)
                    followPageChat(ref)
                    apply(_entries.value) // closes its REQ unless it's a row, a join or a request by now
                }
            }
        }
    }

    /** The relay's own key for [url] (NIP-11): null until known, "" when it gave none. */
    fun relayKey(url: String): String? = relayKeys[url]

    /** A join or leave changed this device's rows: write it into the account's kind 10009 (D4, GroupList.kt). */
    internal fun listChanged() = list.write()

    /** Adds [message] to [ref]'s chat, once; true when it was new. */
    internal fun insert(ref: GroupRef, message: GroupMessage): Boolean {
        val timeline = timelines.getOrPut(ref) { GroupTimeline() }
        if (!timeline.insert(message)) return false
        if (inBatch) {
            // The list goes out when the batch ends; a cleared problem goes now, in order with the batch's others.
            batchTimelines += ref
            update(ref) { if (it.problem == null) it else it.copy(problem = null) }
        } else {
            update(ref) { it.copy(messages = timeline.messages, problem = null) }
        }
        return true
    }

    companion object {
        private const val TAG = "GroupService"
        const val PREFS_NAME = "groups"
        const val TEST_RELAY_FLAG = "groups_test_relay"
        const val ACCOUNT_CHANGED = "You switched accounts."
        private const val LIST_TIMEOUT_MS = 6_000L
        private const val MAX_HELD = 500
        /** A history burst takes one Main hop per 50 ms, not one per frame; a live message waits at most this. */
        private const val FRAME_BATCH_MS = 50L
        private const val KEY_RETRY_MS = 30_000L
        private val REPLACEABLE = setOf(GroupKinds.METADATA, GroupKinds.ADMINS, GroupKinds.MEMBERS)
        private val RELAY_SIGNED = setOf(
            GroupKinds.METADATA, GroupKinds.ADMINS, GroupKinds.MEMBERS, GroupKinds.PUT_USER, GroupVoice.PARTICIPANTS_KIND,
        )

        fun asksToSignIn(ref: GroupRef) = "${ref.host} asks you to sign in to show this group."

        internal fun log(msg: String) { if (BuildConfig.DEBUG) Log.d(TAG, msg) }
    }
}
