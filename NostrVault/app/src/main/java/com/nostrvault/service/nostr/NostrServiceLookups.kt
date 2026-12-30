package com.nostrvault.service

import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.serialization.json.*
import java.util.UUID
import kotlinx.coroutines.sync.withPermit
import kotlin.concurrent.withLock
import com.nostrvault.service.NostrService.Companion.PROFILE_RELAYS
import com.nostrvault.service.NostrService.Companion.RELAY_LIST_CHUNK
import com.nostrvault.service.NostrService.Companion.RELAY_LIST_TIMEOUT_MS
import com.nostrvault.service.NostrService.Companion.TEMP_CLIENT_DISCONNECT_MS
import com.nostrvault.data.remote.WebSocketClient
import com.nostrvault.data.remote.opened
import com.nostrvault.relay.HavenBridge
import com.nostrvault.service.NostrService.ReplaceableLookup
import com.nostrvault.service.NostrService.Companion.isLoopbackRelay
import com.nostrvault.service.relayloading.EngineLoads
import com.nostrvault.service.relayloading.EngineRelayLists

/** How long a lookup waits after its socket drops, for an EOSE still on its way to the collector. */
internal const val GONE_DRAIN_MS = 250L

/** How long relay lists gather before one publish to the lookup maps. */
internal const val RELAY_LIST_BATCH_MS = 50L

    internal fun NostrService.parseRelayListEvent(pubkey: String, tags: List<List<String>>, createdAt: Long) {
        val (readRelays, writeRelays) = profileRepository.parseRelayListTags(tags)
        val offer = relayListCreatedAt.offer(pubkey, readRelays, writeRelays, createdAt)
        if (!offer.accepted) return
        // One map copy per batch, off Main: a cold start brings a list per follow.
        if (offer.schedule) scope.launch(Dispatchers.Default) {
            delay(RELAY_LIST_BATCH_MS)
            val (read, write) = relayListCreatedAt.drain()
            if (read.isNotEmpty()) _relayLists.update { it + read }
            if (write.isNotEmpty()) _outboxRelays.update { it + write }
        }
        if (pubkey.isNotBlank() && pubkey.equals(ownerHexPubkey, ignoreCase = true)) {
            scope.launch(Dispatchers.Main.immediate) { adoptOwnerRelayList(readRelays, writeRelays, createdAt) }
        }
        // The active added account's own list goes into its own copy, never the owner's (#3939).
        if (pubkey.isNotBlank()) activeAddedAccount()?.takeIf { it.first.equals(pubkey, ignoreCase = true) }?.let { (_, npub) ->
            scope.launch(Dispatchers.Main.immediate) { adoptAccountRelayList(npub, readRelays, writeRelays, createdAt) }
        }
    }

    /**
     * The owner's own relay list becomes this device's read and write relays
     * when it is newer than the last change here ([com.nostrvault.relay.OwnRelayList], Logen
     * 2026-11-01). Never publishes. A changed write list restarts the relay
     * through [com.nostrvault.data.local.ConfigStore]: it is the broadcast list.
     */
    internal fun NostrService.adoptOwnerRelayList(read: List<String>, write: List<String>, createdAt: Long) {
        val now = System.currentTimeMillis() / 1000
        val adopt = { cfg: com.nostrvault.relay.HavenConfig -> com.nostrvault.relay.OwnRelayList.adopting(cfg, read, write, createdAt, now) }
        // Every save writes the file; most lists that arrive change nothing.
        val current = configStore.config.value
        if (adopt(current) !== current) configStore.update(adopt)
    }

    internal fun NostrService.parseDmRelayListEvent(pubkey: String, tags: List<List<String>>) {
        val dmRelays = profileRepository.parseDMRelayListTags(tags)
        if (dmRelays.isNotEmpty()) {
            scope.launch(Dispatchers.Main.immediate) {
                _dmRelayLists.value = _dmRelayLists.value + (pubkey to dmRelays)
            }
        }
    }

    internal fun NostrService.parseServerListEvent(pubkey: String, tags: List<List<String>>, createdAt: Long) {
        val servers = profileRepository.parseServerListTags(tags)
        if (servers.isNotEmpty()) {
            scope.launch(Dispatchers.Main.immediate) {
                val known = serverListCreatedAt[pubkey]
                if (known != null && createdAt < known) return@launch
                serverListCreatedAt[pubkey] = createdAt
                _serverLists.value = _serverLists.value + (pubkey to servers)
            }
        }
    }

    // A linked Mac missing from the owner's 10063 is listed by Save in
    // Media servers only. Reading a 10063 never publishes one: it used to
    // republish the user's list on its own (Logen 2026-10-31).

    // ══════════════════════════════════════════════════════════════════
    // Relay list fetching
    // ══════════════════════════════════════════════════════════════════

    /**
     * Fetch relay list (kinds 10002, 10050) for a specific pubkey.
     */
    fun NostrService.fetchRelayList(pubkey: String) {
        // One of this device's accounts also needs its write relays, or each follow has to look them up first
        // (OwnRelayListRefresh.needsFetch, iOS #3451).
        val needed = OwnRelayListRefresh.needsFetch(
            hasInbox = _relayLists.value.containsKey(pubkey), hasDM = _dmRelayLists.value.containsKey(pubkey),
            hasOutbox = _outboxRelays.value.containsKey(pubkey),
        ) { configStore.config.value.allAccountNpubs().any { npubToHex(it).equals(pubkey, ignoreCase = true) } }
        if (!needed) return
        // Someone else's lists come from the engine's directory (lane D-L);
        // the relays are asked only when the engine can't answer.
        if (EngineRelayLists.others(this, listOf(pubkey)).isNotEmpty() && EngineLoads.available) {
            scope.launch(Dispatchers.Default) {
                if (!EngineRelayLists.fill(this@fetchRelayList, listOf(pubkey))) fetchRelayListFromRelays(pubkey)
            }
            return
        }
        fetchRelayListFromRelays(pubkey)
    }

    /** [fetchRelayList] over the lookup sockets: the read relays and the profile indexers. */
    internal fun NostrService.fetchRelayListFromRelays(pubkey: String) {
        val subId = "relays-${UUID.randomUUID().toString().take(8)}"
        val filter = buildMap<String, Any> {
            put("kinds", listOf(10002, 10050))
            put("authors", listOf(pubkey))
            put("limit", 2)
        }

        // The profile relays too: purplepag.es and user.kindpag.es index
        // relay lists, so a stranger's outbox is found when no read relay has it.
        val relays = (configStore.config.value.readRelays.take(3) + PROFILE_RELAYS)
            .distinctBy { com.nostrvault.data.remote.LookupSocketPool.relayKey(it) }
        for (relayUrl in relays) {
            if (!isValidRelayUrl(relayUrl)) continue
            scope.launch(Dispatchers.IO) {
                lookupPool.query(relayUrl, subId, listOf(buildFilterJson(filter)), TEMP_CLIENT_DISCONNECT_MS) { msg ->
                    launch(Dispatchers.Default) { processRelayMessage(msg, relayUrl) }
                }
            }
        }
    }

    internal fun NostrService.fetchServerListImpl(pubkey: String) {
        // NIP-F1: the list lives on the author's own write relays. Not known
        // yet: ask for their 10002 too, then ask those relays once it lands.
        if (_outboxRelays.value[pubkey] == null) {
            fetchRelayList(pubkey)
            scope.launch {
                delay(TEMP_CLIENT_DISCONNECT_MS)
                if (_outboxRelays.value[pubkey] != null) queryServerList(pubkey, outboxOnly = true)
            }
        }
        queryServerList(pubkey)
    }

    private fun NostrService.queryServerList(pubkey: String, outboxOnly: Boolean = false) {
        val subId = "servers-${UUID.randomUUID().toString().take(8)}"
        val filter = buildMap<String, Any> {
            put("kinds", listOf(10063))
            put("authors", listOf(pubkey))
            put("limit", 1)
        }

        val outbox = (_outboxRelays.value[pubkey] ?: emptyList()).take(3)
        val relays = if (outboxOnly) outbox
            else (outbox + configStore.config.value.activeBlastrRelays.take(3)).distinct()
        for (relayUrl in relays) {
            if (!isValidRelayUrl(relayUrl)) continue
            scope.launch(Dispatchers.IO) {
                tempClientSemaphore.withPermit {
                    val client = WebSocketClient(url = relayUrl, scope = scope, answersAuth = true)
                    tempClientsLock.withLock { temporaryClients.add(client) }

                    scope.launch {
                        client.messages.collect { msg ->
                            launch(Dispatchers.Default) {
                                processRelayMessage(msg, relayUrl)
                            }
                        }
                    }

                    client.connect()
                    // Its dial can wait its turn: the time to answer runs from when it is open.
                    if (client.opened(TEMP_CLIENT_OPEN_MS)) {
                        client.send("[\"REQ\",\"$subId\",${buildFilterJson(filter)}]")
                        delay(TEMP_CLIENT_DISCONNECT_MS)
                    }
                    client.disconnect()
                    tempClientsLock.withLock { temporaryClients.remove(client) }
                }
            }
        }
    }

    /** The relays a profile page asks: local, up to 3 feed relays, up to 3 of the profile's outbox. */
    fun NostrService.profileRelayUrls(pubkey: String): List<String> {
        val config = configStore.config.value
        return buildList {
            config.nostrURL?.let { add(it) }
            addAll(config.readRelays.take(3))
            // NIP-65 outbox model: we're fetching events FROM this user, so query
            // their write/outbox relays (where they actually publish), not their
            // read/inbox relays (where others send things TO them).
            _outboxRelays.value[pubkey]?.let { addAll(it.firstDistinctRelays()) }
        }.firstDistinctRelays(6)
    }

    /**
     * Fetch NIP-65 relay lists (kind 10002) for many pubkeys at once, on the
     * pooled lookup sockets. The metadata pool asks for kind 0 only, so a
     * forced [fetchMissingProfiles] never brings these in. Asks the user's own
     * relay and the profile relays (purplepag.es and user.kindpag.es index
     * relay lists).
     */
    fun NostrService.fetchRelayLists(pubkeys: List<String>) {
        if (pubkeys.isEmpty()) return
        relayListChecks.stamp(pubkeys, System.currentTimeMillis() / 1000)
        // Everyone else's from the engine's directory, one batched ask (lane D-L).
        val others = if (EngineLoads.available) EngineRelayLists.others(this, pubkeys) else emptyList()
        if (others.isNotEmpty()) {
            val own = pubkeys - others.toSet()
            scope.launch(Dispatchers.Default) {
                if (!EngineRelayLists.fill(this@fetchRelayLists, others)) fetchRelayListsFromRelays(others)
            }
            if (own.isNotEmpty()) fetchRelayListsFromRelays(own)
            return
        }
        fetchRelayListsFromRelays(pubkeys)
    }

    /** [fetchRelayLists] over the lookup sockets. */
    private fun NostrService.fetchRelayListsFromRelays(pubkeys: List<String>) {
        val relays = (configStore.config.value.readRelays.take(1) + PROFILE_RELAYS)
            .distinct()
            .filter { isValidRelayUrl(it) }
        for (chunk in pubkeys.distinct().chunked(RELAY_LIST_CHUNK)) {
            val filter = buildFilterJson(buildMap<String, Any> {
                put("kinds", listOf(10002))
                put("authors", chunk)
                put("limit", chunk.size)
            })
            for (relayUrl in relays) {
                val subId = "relays-${UUID.randomUUID().toString().take(8)}"
                scope.launch(Dispatchers.IO) {
                    lookupPool.query(relayUrl, subId, listOf(filter), RELAY_LIST_TIMEOUT_MS) { msg ->
                        launch(Dispatchers.Default) { processRelayMessage(msg, relayUrl) }
                    }
                }
            }
        }
    }

    /**
     * The newest signed kind 10050 for [pubkey] across the blastr relays and
     * [alsoAsk], as (relays, created_at), or null if none answered in time.
     * Asks fresh rather than trusting the cached [dmRelayLists], which would
     * let a device adopt its own stale copy.
     */
    internal suspend fun NostrService.fetchNewestDMRelayList(pubkey: String, alsoAsk: List<String>, timeoutMs: Long = 6_000): Pair<List<String>, Long>? {
        val winner = fetchNewestReplaceable(10050, pubkey, alsoAsk, timeoutMs) ?: return null
        return profileRepository.parseDMRelayListTags(winner.tags) to winner.createdAt
    }

    /**
     * The newest signed replaceable event of [kind] by [pubkey] across the
     * blastr relays and [alsoAsk], or null if none answered in time. Asks
     * fresh: the profile caches can hold a list replaced long ago.
     */
    internal suspend fun NostrService.fetchNewestReplaceableImpl(kind: Int, pubkey: String, alsoAsk: List<String>, timeoutMs: Long = 6_000): NostrEvent? =
        lookupNewestReplaceable(kind, pubkey, alsoAsk, timeoutMs).event

    /**
     * [fetchNewestReplaceable], also saying whether "none" was confirmed. [endWhen] (found, relays answered so far)
     * ends the lookup early, the relays still asking counted as silent (Settings > Relays: a copy found and both
     * settling indexers answered, [com.nostrvault.relay.RelayDraft.canEndEarly]). [graceAfterFoundMs]: once a copy is
     * found, end that long after, newest found winning, silent relays given up on (Logen 98fe1822).
     * [notBefore]: this phone's last Save of the list. An older copy ends nothing early, so a relay still holding
     * one can't beat the relays that have the Save; it is returned only when no newer one turned up in time.
     */
    internal suspend fun NostrService.lookupNewestReplaceableImpl(
        kind: Int, pubkey: String, alsoAsk: List<String>, timeoutMs: Long = 6_000, dTag: String? = null,
        endWhen: ((Boolean, Set<String>) -> Boolean)? = null, graceAfterFoundMs: Long? = null, notBefore: Long? = null,
    ): ReplaceableLookup {
        val targets = (configStore.config.value.activeBlastrRelays + alsoAsk)
            .map { it.trim() }
            .filter { it.isNotEmpty() && !isLoopbackRelay(it) }
            .distinct()
        if (targets.isEmpty()) return ReplaceableLookup(null, 0, 0)
        val best = java.util.concurrent.atomic.AtomicReference<NostrEvent?>(null)
        val answered = java.util.concurrent.atomic.AtomicInteger(0)
        val answeredBy = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()
        val reachedBy = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()
        val ahead = java.util.concurrent.atomic.AtomicBoolean(false)
        val newestBy = java.util.concurrent.ConcurrentHashMap<String, NostrEvent>()
        coroutineScope {
            val jobs = java.util.concurrent.CopyOnWriteArrayList<kotlinx.coroutines.Job>()
            val lookup = this
            val grace = java.util.concurrent.atomic.AtomicReference<kotlinx.coroutines.Job?>(null)
            targets.map { url ->
                launch(Dispatchers.IO) {
                    val client = WebSocketClient(url = url, scope = this, autoReconnect = false, answersAuth = true)
                    val ask = askReplaceable(client, json, kind, pubkey, dTag, timeoutMs) { obj ->
                        val ev = parseSignedEvent(obj.toString()) ?: return@askReplaceable
                        if (ev.kind != kind || ev.pubkey != pubkey || !HavenBridge.verifyEvent(obj.toString())) return@askReplaceable
                        if (dTag != null && ev.tags.none { it.size >= 2 && it[0] == "d" && it[1] == dTag }) return@askReplaceable
                        // Dated too far ahead: never the newest copy (an edit signed now would lose to it).
                        if (!ListMerge.notAhead(ev.createdAt)) { ahead.set(true); return@askReplaceable }
                        best.updateAndGet { cur -> if (cur == null || ev.createdAt > cur.createdAt) ev else cur }
                        newestBy.merge(url, ev) { a, b -> if (b.createdAt > a.createdAt) b else a }
                        if (graceAfterFoundMs != null && grace.get() == null && com.nostrvault.relay.RelayDraft.hasLastSave(ev.createdAt, notBefore)) {
                            val g = lookup.launch(start = kotlinx.coroutines.CoroutineStart.LAZY) {
                                kotlinx.coroutines.delay(graceAfterFoundMs)
                                jobs.forEach { it.cancel() }
                            }
                            if (grace.compareAndSet(null, g)) g.start() else g.cancel()
                        }
                    }
                    if (ask.answered) {
                        answered.incrementAndGet()
                        answeredBy.add(url)
                    }
                    if (ask.reached) reachedBy.add(url)
                    if (endWhen != null && endWhen(best.get()?.let { com.nostrvault.relay.RelayDraft.hasLastSave(it.createdAt, notBefore) } == true, answeredBy.toSet())) {
                        jobs.filter { it != coroutineContext[kotlinx.coroutines.Job] }.forEach { it.cancel() }
                    }
                }.also(jobs::add)
            }.joinAll()
            grace.get()?.cancel()
        }
        val newest = best.get()
        val from = newestBy.filterValues { newest != null && it.id == newest.id }.keys
        return ReplaceableLookup(newest, targets.size, answered.get(), answeredBy.toSet(), from.toSet(), ahead.get(), reachedBy.toSet() + answeredBy, newestBy.toMap())
    }

    /**
     * [target]'s follower and following counts and top followers from
     * Vertex, the source npub.world uses. Null
     * when Vertex isn't asked or can't answer: Settings > Appearance has it off
     * (the default), no local key (a bunker or Amber would be asked to sign
     * for every profile opened), no credits, or no answer in time.
     * The request is signed by the active account and names [target].
     * Mirrors iOS NostrService.fetchVertexFollowerCount.
     */
    internal suspend fun NostrService.fetchVertexReputationImpl(target: String, timeoutMs: Long = 6_000): com.nostrvault.data.model.VertexReputation.Reply.Followers? {
        val vertex = com.nostrvault.data.model.VertexReputation
        val now = System.currentTimeMillis()
        vertexCache.answer(target, now)?.let { return it }
        val config = configStore.config.value
        if (!config.vertexLookups || !vertexCache.shouldAsk(now) || config.activeSigningMode() != "local") return null
        val request = withContext(Dispatchers.IO) {
            runCatching { signLocally(vertex.REQUEST_KIND, "", vertex.requestTags(target), forceOwner = false) }.getOrNull()
        } ?: return null

        val reply = withContext(Dispatchers.IO) {
            coroutineScope {
                val client = WebSocketClient(url = vertex.RELAY_URL, scope = this, autoReconnect = false)
                try {
                    withTimeoutOrNull(timeoutMs) {
                        val subId = "vertex-${UUID.randomUUID().toString().take(6)}"
                        val answer = CompletableDeferred<com.nostrvault.data.model.VertexReputation.Reply>()
                        val collector = launch {
                            client.messages.collect { msg ->
                                val arr = runCatching { json.parseToJsonElement(msg).jsonArray }.getOrNull() ?: return@collect
                                if ((arr.getOrNull(0) as? JsonPrimitive)?.contentOrNull != "EVENT") return@collect
                                val obj = (arr.getOrNull(2) as? JsonObject) ?: return@collect
                                val ev = parseSignedEvent(obj.toString()) ?: return@collect
                                val r = vertex.reply(ev.kind, ev.pubkey, ev.tags, ev.content, request.id, target) ?: return@collect
                                if (HavenBridge.verifyEvent(obj.toString())) answer.complete(r)
                            }
                        }
                        launch {
                            client.connectionState.first { it == WebSocketClient.ConnectionState.CONNECTED }
                            // Listen first, so a fast answer isn't missed.
                            client.send("""["REQ","$subId",{"kinds":[${vertex.RESULT_KIND},${vertex.FEEDBACK_KIND}],"#e":["${request.id}"]}]""")
                            client.send("[\"EVENT\",${serializeEvent(request)}]")
                        }
                        client.connect()
                        answer.await().also { collector.cancel() }
                    }
                } finally {
                    client.disconnect()
                    coroutineContext.cancelChildren()
                }
            }
        } ?: return null // No answer in time says nothing about credits.

        vertexCache.record(reply, target, System.currentTimeMillis())
        return reply as? com.nostrvault.data.model.VertexReputation.Reply.Followers
    }
