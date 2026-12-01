package com.nostrvault.service.calls

import android.util.Log
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.remote.WebSocketClient
import com.nostrvault.service.DMService
import com.nostrvault.service.NostrService
import com.nostrvault.service.fetchRecipientDMRelays
import com.nostrvault.service.ownDMInboxRelays
import com.nostrvault.service.publishAuthenticatedResult
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import java.util.UUID
import javax.inject.Inject
import javax.inject.Singleton

/**
 * NIP-AC over relays: listens for kind 21059 wraps to the active account on its own message inbox
 * relays (the same ones DMs arrive on), opens them ([CallWrap.unwrap]) and hands the signals to
 * [CallController]; sends signals to the other person's message inbox ([fetchRecipientDMRelays]),
 * or to our own for the "answered elsewhere" copy.
 *
 * Twin of Apple `CallSignaling.swift` and web `src/net/calls/call-watch.js`.
 */
@Singleton
class CallSignaling @Inject constructor(
    private val configStore: ConfigStore,
    private val nostrService: NostrService,
    private val dmService: DMService,
    private val crypto: AndroidCallCrypto,
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val json = Json { ignoreUnknownKeys = true }
    private val _signals = MutableSharedFlow<NipAcSignal>(extraBufferCapacity = 64)

    /** Opened, signature-checked signals for the active account. The state machine does the rest. */
    val signals: SharedFlow<NipAcSignal> = _signals.asSharedFlow()

    private val seenWraps = object : LinkedHashMap<String, Unit>(256, 0.75f, false) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Unit>?) = size > 2_000
    }
    private var listenJob: Job? = null

    /** How far back a (re)subscription asks; kept small, the state machine drops stale signals anyway. */
    @Volatile var staleSeconds: Int = CallSettings.DEFAULT_STALE_S

    fun start() {
        if (listenJob != null) return
        listenJob = scope.launch {
            configStore.activeAccountHexPubkey.collectLatest { listen(nostrService.activeHexPubkey) }
        }
    }

    private suspend fun listen(me: String) {
        if (me.isEmpty()) return
        val relays = inboxRelays(me)
        if (relays.isEmpty()) {
            Log.w(TAG, "no message inbox relays: calls can't ring here")
            return
        }
        Log.d(TAG, "listening for calls on ${relays.size} relays")
        coroutineScope {
            val clients = relays.map { url ->
                val client = WebSocketClient(url = url, scope = this, keepUpInBackground = true, answersAuth = true)
                val sub = "call-${UUID.randomUUID().toString().take(8)}"
                launch {
                    client.connectionState.collect { s ->
                        if (s == WebSocketClient.ConnectionState.CONNECTED) {
                            val since = System.currentTimeMillis() / 1000 - staleSeconds
                            client.send("[\"REQ\",\"$sub\",{\"kinds\":[${NipAcEvent.WRAP_KIND}],\"#p\":[\"$me\"],\"since\":$since}]")
                        }
                    }
                }
                launch { client.messages.collect { onFrame(it, me) } }
                client.connect()
                client
            }
            try {
                awaitCancellation()
            } finally {
                clients.forEach { it.disconnect() }
            }
        }
    }

    private suspend fun onFrame(frame: String, me: String) {
        val arr = runCatching { json.parseToJsonElement(frame).jsonArray }.getOrNull() ?: return
        if (arr.getOrNull(0)?.jsonPrimitive?.contentOrNull != "EVENT") return
        val wrap = runCatching { arr[2].jsonObject }.getOrNull() ?: return
        val id = wrap["id"]?.jsonPrimitive?.contentOrNull ?: return
        synchronized(seenWraps) {
            if (seenWraps.containsKey(id)) return
            seenWraps[id] = Unit
        }
        if (nostrService.activeHexPubkey != me) return
        val signal = CallWrap.unwrap(crypto, wrap, me) ?: return
        _signals.emit(signal)
    }

    /**
     * Signs, wraps and publishes [send]. True when at least one relay took it. A tap ([userInitiated])
     * may ask Amber; the rest is silent.
     */
    suspend fun send(send: CallEffect.Send, userInitiated: Boolean): Boolean {
        val me = nostrService.activeHexPubkey.ifEmpty { return false }
        val started = System.currentTimeMillis()
        val targets = if (send.alsoToSelf) listOf(send.to, me) else listOf(send.to)
        val wraps = CallWrap.build(
            crypto, send.kind, send.to, send.callId, send.content, send.callType,
            wrapFor = targets, userInitiated = userInitiated,
        ) ?: run {
            Log.w(TAG, "could not sign ${send.kind}")
            return false
        }
        // Done as soon as one of the peer's relays takes it: a relay that never answers (15 s) must not
        // hold up the candidates queued behind an answer. The rest finish on their own.
        val delivered = CompletableDeferred<Boolean>()
        val jobs = wraps.flatMap { (who, wrap) ->
            val relays = if (who == me) inboxRelays(me) else peerRelays(who)
            relays.map { url ->
                scope.launch {
                    val r = dmService.publishAuthenticatedResult(wrap, url, me)
                    if (who == send.to && r == "accepted") delivered.complete(true)
                    if (r != "accepted") Log.d(TAG, "${send.kind} -> $url: $r")
                }
            }
        }
        scope.launch { jobs.joinAll(); delivered.complete(false) }
        val ok = delivered.await()
        Log.d(TAG, "sent ${send.kind} in ${System.currentTimeMillis() - started} ms${if (ok) "" else ": no relay took it"}")
        return ok
    }

    /**
     * The peer's message inbox, looked up once per call: a lookup for someone with no DM list waits
     * ~4 s, and paying that on every candidate put ours 24 s behind the answer (emulator, 12-01).
     */
    private suspend fun peerRelays(peer: String): List<String> {
        val now = System.currentTimeMillis()
        val pending = synchronized(relayCache) {
            relayCache[peer]?.takeIf { now - it.first < RELAY_CACHE_MS }?.second
                // One lookup per peer at a time: the ring's warm-up and the Accept share it.
                ?: scope.async { dmService.fetchRecipientDMRelays(peer) }.also { relayCache[peer] = now to it }
        }
        val relays = pending.await()
        if (relays.isEmpty()) synchronized(relayCache) { if (relayCache[peer]?.second === pending) relayCache.remove(peer) }
        return relays
    }

    private val relayCache = HashMap<String, Pair<Long, kotlinx.coroutines.Deferred<List<String>>>>()

    /** Looks up [peer]'s relays ahead of the first signal (a call or an incoming ring). */
    fun warmUp(peer: String) {
        scope.launch { peerRelays(peer) }
    }

    /** Where others send our calls: our message inbox (10050), then our general inbox (10002 read). */
    private fun inboxRelays(me: String): List<String> {
        val configured = dmService.ownDMInboxRelays(me)
        val advertised = nostrService.dmRelayLists.value[me].orEmpty()
        val inbox = nostrService.relayLists.value[me].orEmpty()
        val seen = HashSet<String>()
        return (configured + advertised + inbox).map { it.trim() }
            .filter { it.isNotEmpty() && !NostrService.isLoopbackRelay(it) && seen.add(it.lowercase().trimEnd('/')) }
            .take(MAX_LISTEN_RELAYS)
    }

    private companion object {
        const val TAG = "Calls"
        const val MAX_LISTEN_RELAYS = 6
        const val RELAY_CACHE_MS = 10 * 60_000L
    }
}
