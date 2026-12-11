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
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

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
        )
    }

    /** RelayListsForC's {pubkey: {write, read, dm}}; null for an error answer. */
    internal fun parseLists(text: String): Map<String, RelayLists>? {
        val o = runCatching { json.parseToJsonElement(text).jsonObject }.getOrNull() ?: return null
        if (o["error"] is JsonPrimitive) {
            Log.i(TAG, "engine relay lists: ${o["error"]?.jsonPrimitive?.contentOrNull}")
            return null
        }
        return o.mapNotNull { (pk, v) ->
            val l = v as? JsonObject ?: return@mapNotNull null
            pk to RelayLists(write = l["write"].listOrNull(), read = l["read"].listOrNull(), dm = l["dm"].listOrNull())
        }.toMap()
    }

    private fun kotlinx.serialization.json.JsonElement?.strings(): List<String> =
        (this as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.contentOrNull }.orEmpty()

    /** null (no event of that kind) stays null; an empty list is a published empty list. */
    private fun kotlinx.serialization.json.JsonElement?.listOrNull(): List<String>? =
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
    /** loadThread only: every event found, checked. */
    val events: List<JsonObject>,
)

/** One person's lists from the engine's directory; null = they published no event of that kind. */
data class RelayLists(val write: List<String>?, val read: List<String>?, val dm: List<String>?)
