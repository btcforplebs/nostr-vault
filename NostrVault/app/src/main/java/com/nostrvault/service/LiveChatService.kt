package com.nostrvault.service

import android.util.Log
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.LiveStream
import com.nostrvault.data.model.ReactionBurst
import com.nostrvault.data.remote.WebSocketClient
import com.nostrvault.relay.HavenBridge
import com.nostrvault.util.Bolt11
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.delay
import kotlinx.coroutines.channels.BufferOverflow
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import javax.inject.Inject
import javax.inject.Singleton

/**
 * NIP-53 live chat: kind 1311 messages, and the kind 9735 zap receipts that
 * appear in the same stream of talk, both addressed to a stream's
 * `30311:<host>:<d>` identifier.
 *
 * Chat for a given stream lives on whichever relays that stream's audience
 * uses, which is not the same set as this vault's feed relays — zap.stream in
 * particular carries most of it. Talking only to the local relay would show an
 * empty room for a stream with a busy one, so this connects to the streaming
 * relays for as long as the viewer is watching and disconnects when they leave.
 */
@Singleton
class LiveChatService @Inject constructor(
    private val configStore: ConfigStore,
    private val nostrService: NostrService,
) {
    companion object {
        private const val TAG = "LiveChatService"
        const val CHAT_KIND = 1311
        const val NOT_SIGNED = "Not sent: it wasn't signed. Your message is back in the box."
        const val NOT_TAKEN = "Not sent: no relay took it. Your message is back in the box."
        const val ZAP_RECEIPT_KIND = 9735
        private const val BACKLOG = 100

        /**
         * Relay lines are shown in batches, at most one every this many ms.
         * Opening a chat brings up to a hundred old lines from each relay, one
         * at a time; publishing each one moved the list a hundred times.
         */
        private const val PUBLISH_DELAY_MS = 150L

        /**
         * Whether the chat should glide to the bottom for this change. Only one
         * new line glides; the first lines and any batch of history jump there,
         * so opening a stream starts at the bottom instead of scrolling through.
         */
        fun animatesScroll(oldCount: Int, newCount: Int): Boolean =
            oldCount > 0 && newCount == oldCount + 1

        /**
         * Fallback chat relays, for a stream that names none of its own.
         *
         * Ordered by where the traffic actually was when this was measured
         * (2026-09-07, 19 live streams): nos.lol carried 86 messages across 5
         * rooms, while relay.zap.stream — the relay every implementation names
         * for this, including mynostrspace.com — served zero kind-1311 events
         * of any kind. It stays in the list because other clients publish
         * there and it may come back, but it is not the one to rely on.
         * nos.lol itself stopped answering and was dropped on 2026-10-12.
         */
        // damus out (Logen 2026-11-29: it bans this house's IP).
        val STREAMING_RELAYS = listOf(
            "wss://relay.primal.net",
            "wss://relay.zap.stream",
        )

        /**
         * Rejoining after the app was in the background asks only for lines
         * from a little before the newest one kept, so the backlog is not
         * fetched again; the overlap covers clocks that disagree.
         */
        const val REJOIN_OVERLAP_SEC = 60L

        /**
         * The relays the chat reads from, most authoritative first: the
         * stream's own `relays` tag, then [STREAMING_RELAYS]. Not the feed
         * relays (P9-5): a stream naming 2 relays opened 9 sockets with 5 feed
         * relays, each asking for the same 100-line backlog.
         */
        internal fun readRelays(chatRelays: List<String>): List<String> =
            (chatRelays + STREAMING_RELAYS).distinct()

        /** The relays a sent line also goes to, as before the read cap: [feedRelays] not already read. */
        internal fun sendOnlyRelays(chatRelays: List<String>, feedRelays: List<String>): List<String> =
            (chatRelays + STREAMING_RELAYS + feedRelays).distinct() - readRelays(chatRelays).toSet()

        /** How long a send waits for a feed relay's OK when no read socket took the line. */
        private const val SEND_OK_MS = 10_000L

        /** The chat REQ for [address], from [since] (unix seconds) when rejoining. */
        fun chatReq(subId: String, address: String, since: Long?): String =
            """["REQ","$subId",{"kinds":[$CHAT_KIND,$ZAP_RECEIPT_KIND],""" +
                """"#a":["$address"],""" +
                (since?.let { """"since":$it,""" } ?: "") +
                """"limit":$BACKLOG}]"""

        /** Where a rejoin starts, from the lines kept; null (the whole backlog) when there are none. */
        fun rejoinSince(kept: List<ChatEntry>): Long? =
            kept.maxOfOrNull { it.createdAt }?.let { (it - REJOIN_OVERLAP_SEC).coerceAtLeast(0) }
    }

    /** One chat line: a message someone typed, or a zap that landed. */
    data class ChatEntry(
        val id: String,
        val pubkey: String,
        val content: String,
        val createdAt: Long,
        /**
         * Non-null for a zap receipt. 0 means the receipt carried no readable
         * amount — a real case, since the amount lives in the embedded request
         * and not every provider copies it onto the receipt.
         */
        val zapSats: Long? = null,
    )

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val json = Json { ignoreUnknownKeys = true }

    /** The joined stream's emoji reactions as they arrive ([LiveReactions]); the screen bursts them. */
    private val _reactions = MutableSharedFlow<ReactionBurst.Arrival>(extraBufferCapacity = 128, onBufferOverflow = BufferOverflow.DROP_OLDEST)
    val reactions: SharedFlow<ReactionBurst.Arrival> = _reactions.asSharedFlow()

    private val _messages = MutableStateFlow<List<ChatEntry>>(emptyList())
    val messages: StateFlow<List<ChatEntry>> = _messages.asStateFlow()

    // Written on IO by join(), read and cleared on Main by send()/leave().
    private val clients = java.util.concurrent.CopyOnWriteArrayList<WebSocketClient>()

    /** The chat's read sockets, for tests (P9-5). */
    internal val readSocketCount: Int get() = clients.size
    private var job: Job? = null
    private var address: String? = null
    /** The stream joined now, and the one left for the background with its lines kept. */
    private var joined: LiveStream? = null
    private var parked: Pair<LiveStream, List<ChatEntry>>? = null

    /**
     * Sats from a BOLT-11 invoice's human-readable prefix.
     *
     * Needed because zap receipts mostly do not say the amount anywhere else.
     * Sampled 12 stream zap receipts off nos.lol (2026-09-07): none carried an
     * `amount` tag, 5 of the 12 had no amount in the embedded request either,
     * and all 12 carried a bolt11 whose prefix gives the number —
     * `lnbc330n…` is 330 nano-BTC, which is 33 sats.
     *
     * The parsing itself moved to [Bolt11] when the wallet needed the same
     * reading before a payment confirmation.
     */
    internal fun satsFromBolt11(invoice: String): Long? = Bolt11.satsOrNull(invoice)

    /** Where a chat line goes besides the read sockets ([sendOnlyRelays]): this vault's feed relays. */
    private fun sendOnly(stream: LiveStream): List<String> =
        sendOnlyRelays(stream.chatRelays, configStore.config.value.activeFeedRelays)

    fun join(stream: LiveStream) = join(stream, kept = emptyList())

    /**
     * The app went to the background with the chat open: its sockets close,
     * since nobody can see the chat, and its lines are kept for [resume].
     */
    fun park() {
        val s = joined ?: return
        val kept = _messages.value
        closeSockets()
        parked = s to kept
    }

    /** Back in front: the parked chat opens again, asking only for what it missed. */
    fun resume() {
        val (s, kept) = parked ?: return
        parked = null
        join(s, kept)
    }

    private fun join(stream: LiveStream, kept: List<ChatEntry>) {
        if (address == stream.address && clients.isNotEmpty()) return
        closeSockets()
        parked = null
        address = stream.address
        joined = stream
        _messages.value = kept
        val since = rejoinSince(kept)

        val subId = "chat-${System.currentTimeMillis().toString(36)}"
        val reactSub = "react-${System.currentTimeMillis().toString(36)}"
        val reactSeen = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()
        val me = nostrService.activeHexPubkey.ifEmpty { null }
        val seen = kept.associateByTo(mutableMapOf()) { it.id }
        val seenLock = Mutex()
        // Read without the lock, so a line every relay sends again skips its signature check (the
        // locked check below stays the one that counts).
        val seenIds = java.util.concurrent.ConcurrentHashMap.newKeySet<String>().apply { addAll(seen.keys) }
        var publishPending = false

        // This join's own clients: leave() can run while the loop below is
        // still opening them, so the job closes whatever it opened when it ends.
        val opened = java.util.concurrent.CopyOnWriteArrayList<WebSocketClient>()
        val joinJob = scope.launch {
            for (url in readRelays(stream.chatRelays)) {
                if (!isActive) break
                val client = WebSocketClient(url, scope, answersAuth = true)
                opened.add(client)
                clients.add(client)
                launch {
                    client.messages.collect { raw ->
                        // The reaction REQ's answers never become chat lines.
                        if (raw.contains("\"$reactSub\"")) {
                            LiveReactions.parse(
                                raw, reactSub, stream.address, System.currentTimeMillis() / 1000, me,
                                seen = { it in reactSeen },
                            ) { HavenBridge.verifyEvent(it) }?.let { r ->
                                if (reactSeen.size > ReactionBurst.MEMORY_MAX) reactSeen.clear()
                                if (reactSeen.add(r.id)) _reactions.tryEmit(r)
                            }
                            return@collect
                        }
                        val entry = parseChatEntry(raw, subId, json, seen = { it in seenIds }) { HavenBridge.verifyEvent(it) }
                            ?: return@collect
                        val startBatch = seenLock.withLock {
                            if (seen.containsKey(entry.id)) false
                            else {
                                seen[entry.id] = entry
                                seenIds.add(entry.id)
                                // Join the batch already waiting, or start one.
                                !publishPending.also { publishPending = true }
                            }
                        }
                        if (startBatch) launch {
                            delay(PUBLISH_DELAY_MS)
                            _messages.value = seenLock.withLock {
                                publishPending = false
                                seen.values.sortedBy { it.createdAt }
                            }
                        }
                    }
                }
                launch {
                    client.connectionState.collect { state ->
                        if (state == WebSocketClient.ConnectionState.CONNECTED) {
                            client.send(chatReq(subId, stream.address, since))
                            client.send(LiveReactions.req(reactSub, stream.address, System.currentTimeMillis() / 1000 - LiveReactions.SLACK_S))
                        }
                    }
                }
                client.connect()
            }
        }
        joinJob.invokeOnCompletion {
            opened.forEach { it.disconnect() }
            clients.removeAll(opened.toSet())
        }
        job = joinJob
    }

    fun leave() {
        closeSockets()
        parked = null
    }

    private fun closeSockets() {
        joined = null
        job?.cancel()
        job = null
        clients.forEach { it.disconnect() }
        clients.clear()
        address = null
    }

    /**
     * Post a chat line. The `a` tag is what makes it a message in this room
     * rather than a loose note, and it carries zap.stream as its relay hint
     * because that is where the other clients look.
     *
     * @return null when at least one relay accepted the send, else why it didn't go.
     */
    suspend fun send(stream: LiveStream, text: String): String? {
        val body = text.trim()
        if (body.isEmpty()) return null
        val signed = try {
            nostrService.signEventAsync(
                kind = CHAT_KIND,
                content = body,
                tags = listOf(
                    // The relay hint names where this room is, so a client
                    // that only has the message can find the rest of it.
                    listOf("a", stream.address, stream.chatRelays.firstOrNull() ?: STREAMING_RELAYS.first()),
                ),
            )
        } catch (e: Exception) {
            Log.w(TAG, "chat signing failed: ${e.message}")
            null
        } ?: return NOT_SIGNED

        return if (publish(stream, signed)) null else NOT_TAKEN
    }

    /**
     * An emoji reaction on the stream (kind 7, [LiveReactions.tags]), sent the
     * way a chat line goes. -> its event id, so the screen shows it at once
     * and drops the relays' echo; null when it couldn't be signed.
     */
    suspend fun react(stream: LiveStream, emoji: String): String? {
        val e = ReactionBurst.oneEmoji(emoji).ifEmpty { return null }
        val signed = try {
            nostrService.signEventAsync(
                kind = LiveReactions.KIND,
                content = e,
                tags = LiveReactions.tags(stream, stream.chatRelays.firstOrNull() ?: STREAMING_RELAYS.first()),
            )
        } catch (ex: Exception) {
            Log.w(TAG, "reaction signing failed: ${ex.message}")
            null
        } ?: return null
        scope.launch { publish(stream, signed) }
        return signed.id
    }

    /** The open read sockets, then this vault's feed relays ([sendOnly]). -> true when one took it. */
    private suspend fun publish(stream: LiveStream, signed: NostrEvent): Boolean {
        val wire = """["EVENT",${eventJson(signed)}]"""
        var accepted = false
        for (client in clients) {
            if (client.send(wire)) accepted = true
        }
        // The feed relays get it too, as before the read cap, on the feed's
        // open sockets when it has them (publishAwaitingOk lends them).
        val extra = sendOnly(stream).map { url ->
            scope.async { runCatching { nostrService.publishAwaitingOk(signed, url, SEND_OK_MS).first }.getOrDefault(false) }
        }
        return accepted || extra.awaitAll().any { it }
    }

    private fun eventJson(event: NostrEvent): String {
        val tags = event.tags.joinToString(",") { tag ->
            "[" + tag.joinToString(",") { "\"" + it.replace("\\", "\\\\").replace("\"", "\\\"") + "\"" } + "]"
        }
        val content = event.content
            .replace("\\", "\\\\").replace("\"", "\\\"")
            .replace("\n", "\\n").replace("\r", "\\r").replace("\t", "\\t")
        return """{"id":"${event.id}","pubkey":"${event.pubkey}","created_at":${event.createdAt},""" +
            """"kind":${event.kind},"tags":[$tags],"content":"$content","sig":"${event.sig}"}"""
    }
}

private val HEX64 = Regex("[0-9a-f]{64}")

/**
 * One chat line from a relay message, or null. Every event is checked before
 * it becomes a line ([verify] is the id and signature check): the relays this
 * reads include the ones the stream's own `relays` tag names, so whoever
 * publishes a stream picks them, and a line says who wrote it only if its
 * signature does. That matters because a line's author can be muted (which
 * publishes the mute list) and opened as a profile route.
 *
 * An id [seen] already (another relay sent it first) is dropped before the
 * signature check, which is the costly part.
 *
 * A zap receipt is signed by the zap provider, and the zapper and their
 * message sit in the embedded request. The request has to verify on its own
 * too; when it doesn't, the zap is still shown, under the provider's key and
 * without the request's text.
 */
internal fun parseChatEntry(
    raw: String,
    expectedSubId: String,
    json: Json,
    seen: (String) -> Boolean = { false },
    verify: (String) -> Boolean,
): LiveChatService.ChatEntry? = try {
    val array = json.parseToJsonElement(raw) as? JsonArray
    if (array == null || array.size < 3 ||
        array[0].jsonPrimitive.content != "EVENT" ||
        array[1].jsonPrimitive.content != expectedSubId
    ) {
        null
    } else {
        val event = array[2].jsonObject
        val kind = event["kind"]?.jsonPrimitive?.content?.toIntOrNull()
        val id = event["id"]?.jsonPrimitive?.content
        val pubkey = event["pubkey"]?.jsonPrimitive?.content
        val createdAt = event["created_at"]?.jsonPrimitive?.content?.toLongOrNull()
        if (id == null || pubkey == null || createdAt == null ||
            !HEX64.matches(id) || !HEX64.matches(pubkey) || seen(id) || !verify(event.toString())
        ) {
            null
        } else {
            val tags = event["tags"]?.jsonArray?.map { t -> t.jsonArray.map { it.jsonPrimitive.content } }
                ?: emptyList()
            when (kind) {
                LiveChatService.CHAT_KIND -> LiveChatService.ChatEntry(
                    id = id,
                    pubkey = pubkey,
                    content = event["content"]?.jsonPrimitive?.content.orEmpty(),
                    createdAt = createdAt,
                )
                LiveChatService.ZAP_RECEIPT_KIND -> {
                    // The zapper and the message are in the embedded request,
                    // which counts only if it verifies too.
                    val request = tags.firstOrNull { it.size >= 2 && it[0] == "description" }
                        ?.get(1)
                        ?.let { runCatching { json.parseToJsonElement(it).jsonObject }.getOrNull() }
                        ?.takeIf { req ->
                            val reqPubkey = req["pubkey"]?.jsonPrimitive?.content
                            reqPubkey != null && HEX64.matches(reqPubkey) && verify(req.toString())
                        }
                    val requestTags = request?.get("tags")?.jsonArray
                        ?.map { t -> t.jsonArray.map { it.jsonPrimitive.content } }
                        ?: emptyList()
                    // Rung order: the request's amount tag, then the
                    // receipt's, then the invoice itself. The invoice is
                    // the one that actually answers most of the time.
                    val sats = (requestTags + tags)
                        .firstOrNull { it.size >= 2 && it[0] == "amount" }
                        ?.get(1)?.toLongOrNull()
                        ?.takeIf { it > 0 }
                        ?.let { it / 1000 }
                        ?: tags.firstOrNull { it.size >= 2 && it[0] == "bolt11" }
                            ?.get(1)
                            ?.let { Bolt11.satsOrNull(it) }
                    LiveChatService.ChatEntry(
                        id = id,
                        pubkey = request?.get("pubkey")?.jsonPrimitive?.content ?: pubkey,
                        content = request?.get("content")?.jsonPrimitive?.content.orEmpty(),
                        createdAt = createdAt,
                        // 0 means "this receipt did not say", not "zero
                        // sats". Showing a 0 next to a bolt states an
                        // amount that was never in the event; the UI shows
                        // the bolt alone instead.
                        zapSats = sats ?: 0L,
                    )
                }
                else -> null
            }
        }
    }
} catch (e: Exception) {
    Log.w("LiveChatService", "unparseable chat message: ${e.message}")
    null
}
