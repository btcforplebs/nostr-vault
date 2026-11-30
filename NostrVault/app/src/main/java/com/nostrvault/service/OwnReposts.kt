package com.nostrvault.service

import android.util.Log
import com.nostrvault.data.remote.LookupSocketPool
import com.nostrvault.service.FeedService.Companion.TAG
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.serialization.json.*
import java.util.UUID

/**
 * The notes an account reposted, read from its own kind 6 / 16 events (NIP-18)
 * on its outbox, the way web does. The repost button's green state is the
 * account's own: a switch starts from nothing and refills from the new
 * account's reposts, and a relaunch keeps yours green.
 */
internal object OwnReposts {
    const val LIMIT = 500
    private const val TIMEOUT_MS = 6_000L
    private const val RETRY_MS = 2_000L

    fun filter(pubkey: String): String =
        """{"kinds":[6,16,5],"authors":["$pubkey"],"limit":$LIMIT}"""

    /**
     * Ids of the notes [pubkey] reposted, among [events]: each kind 6 / 16 by
     * them names its note in its first `e` tag. A repost they deleted (their
     * own kind 5 naming it) does not count.
     */
    fun repostedIds(events: Collection<JsonObject>, pubkey: String): Set<String> {
        val mine = events.filter { it.str("pubkey") == pubkey }
        val deleted = mine.filter { it.int("kind") == 5 }
            .flatMapTo(HashSet()) { ev -> ev.tags().filter { it.size >= 2 && it[0] == "e" }.map { it[1] } }
        return mine.asSequence()
            .filter { it.int("kind") == 6 || it.int("kind") == 16 }
            .filter { it.str("id") !in deleted }
            .mapNotNull { ev -> ev.tags().firstOrNull { it.size >= 2 && it[0] == "e" }?.get(1) }
            .filter { it.length == 64 }
            .toSet()
    }

    private fun JsonObject.str(key: String) = (this[key] as? JsonPrimitive)?.contentOrNull
    private fun JsonObject.int(key: String) = (this[key] as? JsonPrimitive)?.intOrNull
    private fun JsonObject.tags(): List<List<String>> =
        (this["tags"] as? JsonArray).orEmpty().mapNotNull { t ->
            (t as? JsonArray)?.map { (it as? JsonPrimitive)?.contentOrNull ?: "" }
        }

    /**
     * Clears the reposted set whenever the account changes (at launch too),
     * then refills it from that account's own reposts. Asks again when its
     * outbox list changes. A repost tapped meanwhile is kept.
     */
    fun FeedService.startOwnRepostRefill() {
        var shownFor: String? = null
        scope.launch {
            configStore.activeAccountHexPubkey
                .combine(configStore.config.map { it.writeRelays + listOfNotNull(it.nostrURL) }) { _, own -> own }
                .combine(nostrService.outboxRelays) { own, outbox ->
                    val pubkey = nostrService.activeHexPubkey
                    // Its published kind 10002 write list, once the outbox lookup has it.
                    pubkey to (own + outbox[pubkey].orEmpty())
                }
                .distinctUntilChanged()
                .collectLatest { (pubkey, relays) ->
                    if (pubkey != shownFor) {
                        _repostedEventIds.value = emptySet()
                        shownFor = pubkey
                    }
                    if (pubkey.isEmpty()) return@collectLatest
                    val urls = relays.filter { it.isNotBlank() }.filterNot { NostrService.isLoopbackRelay(it) }.distinctBy { LookupSocketPool.relayKey(it) }
                    val found = fetchOwnReposts(pubkey, urls)
                    if (nostrService.activeHexPubkey == pubkey && found.isNotEmpty()) {
                        _repostedEventIds.value = _repostedEventIds.value + found
                    }
                    Log.i(TAG, "own reposts shown for ${pubkey.take(8)}: ${_repostedEventIds.value.size}")
                }
        }
    }

    private suspend fun FeedService.fetchOwnReposts(pubkey: String, urls: List<String>): Set<String> =
        withContext(Dispatchers.IO) {
            val events = java.util.concurrent.ConcurrentHashMap<String, JsonObject>()
            val outcomes = urls.map { url ->
                async {
                    val got = java.util.concurrent.atomic.AtomicInteger()
                    var outcome = ask(url, pubkey, events, got)
                    // A switch closes the pooled sockets just as this asks; one more try.
                    if (outcome != LookupSocketPool.Outcome.EOSE.name && outcome != LookupSocketPool.Outcome.SKIPPED.name) {
                        delay(RETRY_MS)
                        outcome = ask(url, pubkey, events, got)
                    }
                    "${LookupSocketPool.relayKey(url).removePrefix("wss://")}=$outcome/${got.get()}"
                }
            }.awaitAll()
            val ids = repostedIds(events.values, pubkey)
            Log.i(TAG, "own reposts: ${ids.size} for ${pubkey.take(8)} (${outcomes.joinToString()})")
            ids
        }

    private suspend fun FeedService.ask(
        url: String,
        pubkey: String,
        events: MutableMap<String, JsonObject>,
        got: java.util.concurrent.atomic.AtomicInteger,
    ): String = try {
        lookupPool.query(url, "myrp-${UUID.randomUUID().toString().take(6)}", listOf(filter(pubkey)), TIMEOUT_MS) { msg ->
            runCatching {
                val parsed = json.parseToJsonElement(msg).jsonArray
                if (parsed.size < 3 || parsed[0].jsonPrimitive.contentOrNull != "EVENT") return@runCatching
                val ev = parsed[2].jsonObject
                ev["id"]?.jsonPrimitive?.contentOrNull?.let { events[it] = ev; got.incrementAndGet() }
            }
        }.name
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        "error ${e.message}"
    }
}
