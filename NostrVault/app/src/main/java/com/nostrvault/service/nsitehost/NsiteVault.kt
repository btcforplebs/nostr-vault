package com.nostrvault.service.nsitehost

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.remote.LookupSocketPool
import com.nostrvault.relay.VerifiedEvents
import com.nostrvault.service.BlossomService
import com.nostrvault.service.NostrService
import com.nostrvault.service.clientFor
import com.nostrvault.service.handleRawQueryMessage
import java.io.File
import java.io.IOException
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import okhttp3.OkHttpClient
import okhttp3.Request

/** The account's sites as this phone's Vault holds them. Nothing is written to the Vault here, or deleted from it. */
interface NsiteVault {
    /** The account's sites as signed, newest version of each. */
    suspend fun manifests(account: String): List<NsiteHostLogic.Manifest>

    /**
     * The account's own delete requests that name one of [sites]. Only those: a site the Vault merely doesn't answer
     * for (still starting, a relay set in its place) stays listed.
     */
    suspend fun deletions(account: String, sites: List<NsiteSite>): List<NsiteHostLogic.Deletion>

    /** A site file whose content hashes to [sha], or null when the Vault doesn't hold it. Blocks. */
    fun blob(sha: String): File?

    /** Which of [blobs] the Vault holds, with their sizes. */
    suspend fun held(blobs: List<String>): Map<String, Long>

    /** Drops this app's working copies of files no listed site uses. */
    fun prune(sites: List<NsiteSite>)
}

/** Working copies of site files, each checked against its hash once, then served from here. */
class NsiteBlobs(private val dir: File, private val fetch: (sha: String, into: File) -> Boolean) {
    private val locks = ConcurrentHashMap<String, Any>()

    fun get(sha: String): File? {
        if (!NsiteHostLogic.isSha(sha)) return null
        val dest = File(dir, sha)
        if (dest.isFile) return dest
        // Several visitors may ask for the same file at once: one fetch.
        synchronized(locks.computeIfAbsent(sha) { Any() }) {
            if (dest.isFile) return dest
            var tmp: File? = null
            return try {
                dir.mkdirs()
                tmp = File.createTempFile("get-", ".tmp", dir)
                if (fetch(sha, tmp) && NsiteHostLogic.sha256(tmp) == sha && tmp.renameTo(dest)) dest else null
            } catch (_: IOException) {
                null
            } finally {
                tmp?.delete()
            }
        }
    }

    fun prune(sites: List<NsiteSite>) {
        val keep = sites.flatMapTo(HashSet()) { it.version.paths.values }
        dir.listFiles()?.forEach { if (it.name !in keep) it.delete() }
    }
}

/** The Vault this phone uses: its own, or the relay and media server set in its place. */
class LiveNsiteVault(
    cacheDir: File,
    private val config: ConfigStore,
    private val nostr: NostrService,
    private val blossom: BlossomService,
) : NsiteVault {
    private val blobs = NsiteBlobs(File(cacheDir, "nsite-host"), ::download)

    override fun blob(sha: String): File? = blobs.get(sha)
    override fun prune(sites: List<NsiteSite>) = blobs.prune(sites)

    override suspend fun manifests(account: String): List<NsiteHostLogic.Manifest> {
        val filter = """{"kinds":[${NsiteHostLogic.ROOT_SITE_KIND},${NsiteHostLogic.NAMED_SITE_KIND}],"authors":["$account"],"limit":200}"""
        val found = ask(listOf(filter))
        return withContext(Dispatchers.Default) { NsiteHostLogic.newest(found.mapNotNull { manifestOf(it, account) }) }
    }

    override suspend fun deletions(account: String, sites: List<NsiteSite>): List<NsiteHostLogic.Deletion> {
        if (sites.isEmpty()) return emptyList()
        fun list(of: List<String>) = of.joinToString(",") { JsonPrimitive(it).toString() }
        val ids = list(sites.map { it.version.id })
        // A root site's address is written with and without its last colon.
        val addresses = list(sites.flatMap { s -> NsiteHostLogic.address(account, s.d).let { listOf(it, it.removeSuffix(":")) } }.distinct())
        val found = ask(listOf("""{"kinds":[5],"authors":["$account"],"#e":[$ids]}""", """{"kinds":[5],"authors":["$account"],"#a":[$addresses]}"""))
        return withContext(Dispatchers.Default) { found.mapNotNull { deletionOf(it, account) } }
    }

    private suspend fun ask(filters: List<String>): Collection<JsonObject> {
        val relay = config.config.value.nostrURL ?: return emptyList()
        if (!NostrService.isLoopbackRelay(relay)) return nostr.queryRawEvents(filters, listOf(relay))
        return askOwn(nostr.lookupPool, relay, filters) { msg, subId, into -> nostr.handleRawQueryMessage(msg, subId, into) }
    }

    override suspend fun held(blobs: List<String>): Map<String, Long> = withContext(Dispatchers.IO) {
        val (client, base) = store() ?: return@withContext emptyMap()
        buildMap {
            for (sha in blobs) {
                try {
                    client.newCall(Request.Builder().url("$base/$sha").head().build()).execute().use {
                        if (it.code == 200) put(sha, it.header("Content-Length")?.toLongOrNull()?.coerceAtLeast(0) ?: 0)
                    }
                } catch (_: IOException) {
                    // Counted as not here; asked again at the next look.
                }
            }
        }
    }

    private fun store(): Pair<OkHttpClient, String>? {
        val base = blossom.localBlossomURL()?.trimEnd('/') ?: return null
        return blossom.clientFor(base) to base
    }

    private fun download(sha: String, into: File): Boolean {
        val (client, base) = store() ?: return false
        return client.newCall(Request.Builder().url("$base/$sha").build()).execute().use { reply ->
            if (reply.code != 200) return false
            into.outputStream().use { out -> reply.body?.byteStream()?.copyTo(out) }
            true
        }
    }

    companion object {
        /**
         * This phone's own Vault, which is up. Something else may have asked it while it was starting, and the pool then
         * skips a relay for two minutes: this ask goes past that wait. Every other relay's wait stays.
         */
        internal suspend fun askOwn(
            pool: LookupSocketPool, relay: String, filters: List<String>, read: (msg: String, subId: String, into: MutableMap<String, JsonObject>) -> Unit,
        ): Collection<JsonObject> {
            val subId = "sites-${UUID.randomUUID().toString().take(8)}"
            val found = ConcurrentHashMap<String, JsonObject>()
            pool.queryPastCooldown(relay, subId, filters, ASK_MS) { read(it, subId, found) }
            return found.values.toList()
        }

        private const val ASK_MS = 5_000L

        /** Only a delete [account] itself signed. */
        internal fun deletionOf(
            event: JsonObject, account: String, signed: (JsonObject) -> Boolean = { VerifiedEvents.verify(it) },
        ): NsiteHostLogic.Deletion? = runCatching {
            if (event["pubkey"]?.jsonPrimitive?.contentOrNull != account || event["kind"]?.jsonPrimitive?.intOrNull != 5) return null
            val tags = (event["tags"] as? JsonArray).orEmpty().map { tag -> (tag as JsonArray).map { it.jsonPrimitive.content } }
            fun named(tag: String) = tags.filter { it.size > 1 && it[0] == tag }.mapTo(HashSet()) { it[1] }
            NsiteHostLogic.Deletion(event["created_at"]?.jsonPrimitive?.longOrNull ?: return null, named("e"), named("a"))
                .takeIf { signed(event) }
        }.getOrNull()

        /** Only a site [account] itself signed: a relay set in the Vault's place could answer with anything. */
        internal fun manifestOf(
            event: JsonObject, account: String, signed: (JsonObject) -> Boolean = { VerifiedEvents.verify(it) },
        ): NsiteHostLogic.Manifest? = runCatching {
            if (event["pubkey"]?.jsonPrimitive?.contentOrNull != account) return null
            NsiteHostLogic.manifest(
                id = event["id"]?.jsonPrimitive?.contentOrNull ?: return null,
                kind = event["kind"]?.jsonPrimitive?.intOrNull ?: return null,
                createdAt = event["created_at"]?.jsonPrimitive?.longOrNull ?: return null,
                tags = (event["tags"] as? JsonArray).orEmpty().map { tag -> (tag as JsonArray).map { it.jsonPrimitive.content } },
            )?.takeIf { signed(event) }
        }.getOrNull()
    }
}
