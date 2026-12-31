package com.nostrvault.service.relayloading

import android.util.Log
import com.nostrvault.relay.HavenBridge
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull

/**
 * The engine's load calls (haven-go relay_loads.go, lane E3), for lane D-L:
 * the app reads the Vault and asks the engine for "more". The engine picks
 * the relays (NIP-65 Router), merges the REQs (Planner), keeps one cursor per
 * relay and filter chunk, checks every id and signature, and stores feed
 * kinds in the Vault's /feed, where the app's live /feed REQ sees them arrive.
 *
 * Every call blocks up to 20 s in the engine, so each runs on IO. Null means
 * the engine can't answer (not loaded, not running, importing); the caller
 * then keeps its old path.
 */
object EngineLoads {
    private const val TAG = "EngineLoads"
    private const val ENGINE_CALLS = 6
    private val json = Json { ignoreUnknownKeys = true }
    // At most 6 at a time: each blocks up to 20 s, and fast thread taps
    // (4 calls each) must not take every IO thread.
    private val callScope = CoroutineScope(SupervisorJob() + Dispatchers.IO.limitedParallelism(ENGINE_CALLS))

    private external fun loadOlderNative(feed: String, until: Long): ByteArray?
    private external fun loadProfileNative(pubkey: String, until: Long): ByteArray?
    private external fun loadThreadNative(id: String, author: String, hint: String): ByteArray?
    private external fun relayListsForNative(pubkeys: String): ByteArray?

    /** Whether the engine library is in this process (it answers "not running" itself). */
    val available: Boolean get() = HavenBridge.isLoaded

    /** The next page older than [untilSec] of [feed] ("following") into /feed. */
    suspend fun loadOlder(feed: String, untilSec: Long): LoadResult? =
        call("LoadOlderC") { loadOlderNative(feed, untilSec) }?.let(::parseLoad)

    /** The next page older than [untilSec] of [pubkey]'s notes into /feed. */
    suspend fun loadProfile(pubkey: String, untilSec: Long): LoadResult? =
        call("LoadProfileC") { loadProfileNative(pubkey, untilSec) }?.let(::parseLoad)

    /** [id]'s replies, reactions, reposts and zaps, and the note itself when it isn't here. */
    suspend fun loadThread(id: String, author: String?, hint: String?): LoadResult? =
        call("LoadThreadC") { loadThreadNative(id, author.orEmpty(), hint.orEmpty()) }?.let(::parseLoad)

    /** The directory's relay lists for [pubkeys], fetched when missing. */
    suspend fun relayListsFor(pubkeys: Collection<String>): Map<String, RelayLists>? {
        if (pubkeys.isEmpty()) return emptyMap()
        val arg = JsonArray(pubkeys.distinct().map(::JsonPrimitive)).toString()
        return call("RelayListsForC") { relayListsForNative(arg) }?.let(::parseLists)
    }

    private suspend fun call(name: String, native: () -> ByteArray?): String? {
        if (!available) return null
        // On its own scope and awaited: the native call can't be cancelled,
        // so a caller that stops waiting (a timeout, a closed screen) leaves
        // it to finish here instead of blocking on it.
        val caller = currentCoroutineContext()[Job]
        val raw = callScope.async {
            // Queued behind other calls while its caller gave up: skip it, so
            // stale asks from fast taps don't delay newer ones (Tron, #3521).
            if (caller?.isActive == false) return@async null
            try {
                native()
            } catch (e: UnsatisfiedLinkError) {
                Log.w(TAG, "$name unavailable: ${e.message}")
                null
            }
        }.await() ?: return null
        return raw.toString(Charsets.UTF_8)
    }

    /** A load call's answer; null for an error answer (engine not running, bad input). */
    internal fun parseLoad(text: String): LoadResult? {
        val o = runCatching { json.parseToJsonElement(text).jsonObject }.getOrNull() ?: return null
        val error = o["error"]?.jsonPrimitive?.contentOrNull
        if (!error.isNullOrEmpty()) {
            Log.i(TAG, "engine load: $error")
            return null
        }
        return LoadResult(
            stored = o["stored"]?.jsonPrimitive?.intOrNull ?: 0,
            done = o["done"]?.jsonPrimitive?.booleanOrNull ?: false,
            relays = o["relays"]?.jsonPrimitive?.intOrNull ?: 0,
            unreached = o["unreached"].strings(),
            events = (o["events"] as? JsonArray)?.mapNotNull { it as? JsonObject }.orEmpty(),
            floor = (o["floor"] as? JsonPrimitive)?.longOrNull?.takeIf { it > 0 },
            cursors = (o["cursors"] as? JsonArray)?.mapNotNull(::parseCursor).orEmpty(),
        )
    }

    /** One relay of a profile scroll. Neither done nor a place to go on from says nothing, so it counts as not done from the top. */
    private fun parseCursor(e: JsonElement): EngineCursor? {
        val c = e as? JsonObject ?: return null
        val relay = (c["relay"] as? JsonPrimitive)?.contentOrNull?.takeIf { it.isNotEmpty() } ?: return null
        val done = (c["done"] as? JsonPrimitive)?.booleanOrNull ?: false
        return EngineCursor(relay, until = (c["until"] as? JsonPrimitive)?.longOrNull?.takeIf { it > 0 } ?: Long.MAX_VALUE, done = done)
    }

    /** RelayListsForC's {pubkey: {write, read, dm, dm_created_at}}; null for an error answer. */
    internal fun parseLists(text: String): Map<String, RelayLists>? {
        val o = runCatching { json.parseToJsonElement(text).jsonObject }.getOrNull() ?: return null
        if (o["error"] is JsonPrimitive) {
            Log.i(TAG, "engine relay lists: ${o["error"]?.jsonPrimitive?.contentOrNull}")
            return null
        }
        return o.mapNotNull { (pk, v) ->
            val l = v as? JsonObject ?: return@mapNotNull null
            pk to RelayLists(write = l["write"].listOrNull(), read = l["read"].listOrNull(), dm = l["dm"].listOrNull(),
                dmAt = (l["dm_created_at"] as? JsonPrimitive)?.longOrNull?.takeIf { it > 0 })
        }.toMap()
    }

    private fun JsonElement?.strings(): List<String> =
        (this as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.contentOrNull }.orEmpty()

    /** null (no event of that kind) stays null; an empty list is a published empty list. */
    private fun JsonElement?.listOrNull(): List<String>? =
        if (this == null || this is JsonNull) null else strings()
}

/** A load call's answer (haven-go loadResult). */
data class LoadResult(
    /** New notes written to /feed. */
    val stored: Int,
    /** Every relay has nothing older. */
    val done: Boolean,
    /** Relays asked. */
    val relays: Int,
    /** Authors no usable relay could be asked for. */
    val unreached: List<String>,
    /** Found and checked, but not in /feed: a thread's, or a stranger's posts. */
    val events: List<JsonObject>,
    /** loadProfile: posts older than this may have a gap above them. Null is not "all clear"; only [done] is. */
    val floor: Long? = null,
    /** loadProfile: where each relay of this scroll is. */
    val cursors: List<EngineCursor> = emptyList(),
) {
    /** loadProfile: it tells how far it got. One that can't gives no ground to call a list complete. */
    val saysHowFar: Boolean get() = done || floor != null || cursors.isNotEmpty()
}

/** One relay of an engine scroll (haven-go relayCursor): where it still has to page from, or [done]. */
data class EngineCursor(val relay: String, val until: Long, val done: Boolean)

/** One person's lists from the engine's directory; null = they published no event of that kind. */
data class RelayLists(
    val write: List<String>?, val read: List<String>?, val dm: List<String>?,
    /** The 10050's own date. */
    val dmAt: Long? = null,
)
