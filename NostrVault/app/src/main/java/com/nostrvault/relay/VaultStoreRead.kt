package com.nostrvault.relay

import android.util.Log
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.longOrNull
import java.io.File

/**
 * The Vault's rows straight from the on-device store (Logen 2026-11-14,
 * Android twin of iOS NostrService+VaultDirectRead): the engine runs in this
 * process, so the read asks it directly (haven-go QueryVaultC) instead of
 * over the local relay socket. No port, health check or socket handshake to
 * wait for. Live updates and the Mac relay stay on the socket.
 *
 * The store answers with the socket's read rules for / and /inbox: blocked
 * and brought-over accounts hidden, never private or chat. When it can't
 * answer (engine starting, import, a stop) [query] gives null and the caller
 * reads over the socket as before.
 */
object VaultStoreRead {
    private const val TAG = "VaultStoreRead"

    /** QueryVaultC takes at most this many filters per call. */
    internal const val MAX_FILTERS = 8

    /** Folder and file of the saved Vault screens this read replaced. */
    private const val OLD_SNAPSHOT_FOLDER = "vault-snapshots"
    private const val OLD_SNAPSHOT_FILE = "vault_snapshot.json"

    private val json = Json { ignoreUnknownKeys = true }

    private external fun queryVaultNative(request: ByteArray): ByteArray?

    /**
     * The local outbox's and inbox's events for [filters] (nostr filter JSON
     * objects), newest first, one per id; null when the store can't answer.
     * Blocking: call off the main thread.
     */
    fun query(filters: List<String>): List<JsonObject>? = queryIfChanged(filters, null)?.rows

    /** A read's rows, and whether the store said it is unchanged since [Since]'s last answer (no rows then). */
    data class Answer(val rows: List<JsonObject>, val unchanged: Boolean)

    /**
     * [query], skipped when the store and its read rules are as they were for
     * [since]'s last answer to these filters (V-D11/V-D13): the engine then
     * answers "unchanged" with no rows, so a Vault entry or tick with nothing
     * new costs no read, encode or parse. Anything stored since, even dated
     * before the newest held, makes the read whole again (Logen 11-14). More
     * than [MAX_FILTERS] filters always read whole.
     */
    fun queryIfChanged(filters: List<String>, since: Since?): Answer? {
        if (!HavenBridge.isLoaded || filters.isEmpty()) return null
        val single = filters.size <= MAX_FILTERS
        val key = request(filters)
        val ifNot = if (single) since?.versionFor(key) else null
        val answers = filters.chunked(MAX_FILTERS).map { chunk ->
            val answer = try {
                queryVaultNative(request(chunk, ifNot).toByteArray(Charsets.UTF_8))
            } catch (e: UnsatisfiedLinkError) {
                Log.w(TAG, "QueryVaultC unavailable: ${e.message}")
                null
            } ?: return null
            parse(answer.toString(Charsets.UTF_8)) ?: return null
        }
        if (single) since?.answered(key, answers.single().version)
        if (single && answers.single().unchanged) return Answer(emptyList(), unchanged = true)
        return Answer(merge(answers.map { it.events }), unchanged = false)
    }

    /**
     * The version of one caller's last whole answer, per filters. [forget] when
     * the caller drops what it held (an account switch), so its next read is whole.
     */
    class Since {
        private var key: String? = null
        private var version: String? = null

        @Synchronized internal fun versionFor(key: String): String? = version.takeIf { this.key == key }

        @Synchronized internal fun answered(key: String, version: String?) {
            this.key = key
            this.version = version
        }

        @Synchronized fun forget() {
            key = null
            version = null
        }
    }

    /** One list from each call's answer: one event per id, newest first. */
    internal fun merge(answers: List<List<JsonObject>>): List<JsonObject> {
        val byId = LinkedHashMap<String, JsonObject>()
        for (event in answers.flatten()) {
            val id = (event["id"] as? JsonPrimitive)?.contentOrNull ?: continue
            byId.putIfAbsent(id, event)
        }
        return byId.values.sortedByDescending { (it["created_at"] as? JsonPrimitive)?.longOrNull ?: 0L }
    }

    /** QueryVaultC's request for [filters], answered "unchanged" when the store is still at [ifNot]. */
    internal fun request(filters: List<String>, ifNot: String? = null): String =
        filters.joinToString(",", "{\"filters\":[", "]") +
            (ifNot?.let { ",\"if_not\":" + kotlinx.serialization.json.JsonPrimitive(it) } ?: "") + "}"

    /** One QueryVaultC answer: its events, the store's version, and whether it was unchanged. */
    internal data class Parsed(val events: List<JsonObject>, val version: String?, val unchanged: Boolean)

    /** QueryVaultC's [answer]; null for an error ("vault read not ready" too) or a bad answer. */
    internal fun parse(answer: String): Parsed? {
        val obj = runCatching { json.parseToJsonElement(answer) as? JsonObject }.getOrNull() ?: return null
        if (obj["error"] != null) return null
        val events = obj["events"] as? JsonArray ?: return null
        val version = (obj["version"] as? JsonPrimitive)?.contentOrNull?.takeIf { it.isNotEmpty() }
        val unchanged = (obj["unchanged"] as? JsonPrimitive)?.contentOrNull == "true"
        return Parsed(events.mapNotNull { it as? JsonObject }, version, unchanged && version != null)
    }

    /** The events in QueryVaultC's [answer]; null for an error ("vault read not ready" too) or a bad answer. */
    internal fun events(answer: String): List<JsonObject>? = parse(answer)?.events

    /** Deletes the saved Vault screens of earlier builds. Blocking. */
    fun removeOldSavedScreens(appSupportDir: File) {
        runCatching {
            File(appSupportDir, OLD_SNAPSHOT_FOLDER).deleteRecursively()
            File(appSupportDir, OLD_SNAPSHOT_FILE).delete()
        }
    }
}
