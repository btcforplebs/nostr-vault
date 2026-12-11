package com.nostrvault.service.cashu

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.service.FeedService
import com.nostrvault.service.NostrService
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put
import okhttp3.OkHttpClient
import okhttp3.Request
import java.util.concurrent.TimeUnit
import javax.inject.Inject
import javax.inject.Singleton

/** One mint on the set-up list. [followers] is how many people you follow recommend it (NIP-87). */
data class MintChoice(
    val url: String,
    val name: String,
    val followers: Int = 0,
    val suggested: Boolean = false,
)

/** A pasted mint's NUT-06 answer: its name, and whether it takes sats at all. */
data class MintInfo(val url: String, val name: String, val sat: Boolean)

/**
 * The mints the built-in wallet's set-up screen offers (D3; design §5 and
 * RESEARCH/NV_WALLET_MINT_ONBOARDING_2026_12_11.md Option B): the ones people
 * you follow recommend (NIP-87 kind 38000 with a `k` of 38172), plus a short
 * vetted list marked "suggested". Nothing is ever picked for the user (Logen
 * 2026-11-25: "no single default … let the user pick"). Apple twin
 * `Services/Cashu/MintRecommendations.swift`.
 */
@Singleton
class MintRecommendations @Inject constructor(
    private val nostrService: NostrService,
    private val feedService: FeedService,
    private val configStore: ConfigStore,
) {
    /** The vetted list, then every mint people you follow recommend, most-recommended first. */
    suspend fun load(me: String): List<MintChoice> {
        val follows = feedService.followedPubkeys.value.filter { it != me }.toSet()
        if (follows.isEmpty()) return merge(emptyMap())
        val relays = relays(me)
        val recs = runCatching {
            follows.chunked(AUTHORS_PER_REQ).flatMap { chunk ->
                nostrService.queryRawEvents(listOf(recFilter(chunk)), relays, timeoutMs = 6_000L)
            }
        }.getOrDefault(emptyList())
        val unresolved = addressesWithoutUrl(recs)
        val announcements = if (unresolved.isEmpty()) emptyList() else runCatching {
            nostrService.queryRawEvents(listOf(announcementFilter(unresolved)), relays, timeoutMs = 6_000L)
        }.getOrDefault(emptyList())
        return merge(count(recs, follows, urlsByAddress(announcements)))
    }

    /** Your relay, the relays you read from, and your own NIP-65 list. */
    private fun relays(me: String): List<String> {
        val config = configStore.config.value
        val candidates = buildList {
            config.nostrURL?.let { add(it) }
            addAll(config.readRelays)
            addAll(nostrService.relayLists.value[me].orEmpty())
        }
        val seen = HashSet<String>()
        return candidates.map { it.trim() }
            .filter { it.isNotEmpty() && seen.add(it.lowercase().trimEnd('/')) }
            .take(8)
    }

    /**
     * A pasted URL's NUT-06 name (`GET /v1/info`) and whether it takes sats,
     * read from `GET /v1/keysets` by the engine's own rule (an active "sat"
     * keyset), since many mints list no methods in their info. Null when it
     * isn't a mint we can reach.
     */
    suspend fun info(raw: String): MintInfo? {
        val url = normalize(raw) ?: return null
        return withContext(Dispatchers.IO) {
            runCatching {
                val info = getJson("$url/v1/info") ?: return@runCatching null
                val keysets = getJson("$url/v1/keysets") ?: return@runCatching null
                parseInfo(url, info, keysets)
            }.getOrNull()
        }
    }

    private fun getJson(url: String): JsonObject? =
        http.newCall(Request.Builder().url(url).build()).execute().use { res ->
            if (!res.isSuccessful) return null
            CashuReply.json.parseToJsonElement(res.body?.string() ?: return null).jsonObject
        }

    companion object {
        const val RECOMMENDATION_KIND = 38000
        const val CASHU_MINT_KIND = 38172
        private const val AUTHORS_PER_REQ = 250

        /**
         * Checked live 2026-12-11 (NUT-07/09/11/12 all true). Coinos is left
         * out: its info lists no melt methods. Same list as Apple.
         */
        val VETTED = listOf(
            MintChoice("https://mint.minibits.cash/Bitcoin", "Minibits", suggested = true),
            MintChoice("https://mint.macadamia.cash", "Macadamia", suggested = true),
            MintChoice("https://mint.cubabitcoin.org", "Cuba Bitcoin", suggested = true),
        )

        private val http: OkHttpClient by lazy {
            OkHttpClient.Builder().callTimeout(10, TimeUnit.SECONDS).build()
        }

        /** The engine's NormalizeMintURL: https (http only on loopback), lower-case host, no trailing slash. */
        fun normalize(raw: String): String? {
            val uri = runCatching { java.net.URI(raw.trim()) }.getOrNull() ?: return null
            val host = uri.host?.lowercase() ?: return null
            if (uri.userInfo != null || uri.rawQuery != null || uri.rawFragment != null) return null
            when (uri.scheme?.lowercase()) {
                "https" -> Unit
                "http" -> if (host != "127.0.0.1" && host != "localhost" && host != "[::1]" && host != "::1") return null
                else -> return null
            }
            val port = if (uri.port == -1) "" else ":${uri.port}"
            return "${uri.scheme.lowercase()}://$host$port${uri.rawPath.orEmpty()}".trimEnd('/')
        }

        fun recFilter(authors: List<String>): String = buildJsonObject {
            put("kinds", buildJsonArray { add(JsonPrimitive(RECOMMENDATION_KIND)) })
            put("authors", buildJsonArray { authors.forEach { add(JsonPrimitive(it)) } })
            put("#k", buildJsonArray { add(JsonPrimitive(CASHU_MINT_KIND.toString())) })
            put("limit", 500)
        }.toString()

        /** One REQ for the announcements behind `a`-only recommendations. */
        fun announcementFilter(addresses: Set<String>): String {
            val parts = addresses.mapNotNull { it.split(':', limit = 3).takeIf { p -> p.size == 3 } }
            return buildJsonObject {
                put("kinds", buildJsonArray { add(JsonPrimitive(CASHU_MINT_KIND)) })
                put("authors", buildJsonArray { parts.map { it[1] }.distinct().forEach { add(JsonPrimitive(it)) } })
                put("#d", buildJsonArray { parts.map { it[2] }.distinct().forEach { add(JsonPrimitive(it)) } })
            }.toString()
        }

        private fun tags(ev: JsonObject): List<List<String>> =
            (ev["tags"] as? JsonArray).orEmpty().mapNotNull { t ->
                (t as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.contentOrNull }
            }

        private fun isCashuRec(ev: JsonObject): Boolean =
            ev["kind"]?.jsonPrimitive?.longOrNull == RECOMMENDATION_KIND.toLong() &&
                tags(ev).any { it.size >= 2 && it[0] == "k" && it[1] == CASHU_MINT_KIND.toString() }

        private fun aTags(ev: JsonObject): List<String> =
            tags(ev).filter { it.size >= 2 && it[0] == "a" && it[1].startsWith("$CASHU_MINT_KIND:") }.map { it[1] }

        private fun uTags(ev: JsonObject): List<String> =
            tags(ev).filter { it.size >= 2 && it[0] == "u" }.mapNotNull { normalize(it[1]) }

        /** Cashu recommendations that name their mint only by `a`, with no `u` to read. */
        fun addressesWithoutUrl(recs: List<JsonObject>): Set<String> =
            recs.filter { isCashuRec(it) && uTags(it).isEmpty() }.flatMap { aTags(it) }.toSet()

        /** `38172:<pubkey>:<d>` → the announcement's mint URL. */
        fun urlsByAddress(announcements: List<JsonObject>): Map<String, String> =
            announcements.mapNotNull { ev ->
                if (ev["kind"]?.jsonPrimitive?.longOrNull != CASHU_MINT_KIND.toLong()) return@mapNotNull null
                val pubkey = ev["pubkey"]?.jsonPrimitive?.contentOrNull ?: return@mapNotNull null
                val t = tags(ev)
                val d = t.firstOrNull { it.size >= 2 && it[0] == "d" }?.get(1) ?: return@mapNotNull null
                val url = t.firstOrNull { it.size >= 2 && it[0] == "u" }?.get(1)?.let(::normalize) ?: return@mapNotNull null
                "$CASHU_MINT_KIND:$pubkey:$d" to url
            }.toMap()

        /**
         * How many people you follow recommend each mint. One person counts
         * once per mint, however many events they published; authors you
         * don't follow never count.
         */
        fun count(recs: List<JsonObject>, follows: Set<String>, byAddress: Map<String, String> = emptyMap()): Map<String, Int> {
            val who = HashMap<String, MutableSet<String>>()
            for (ev in recs) {
                if (!isCashuRec(ev)) continue
                val author = ev["pubkey"]?.jsonPrimitive?.contentOrNull ?: continue
                if (author !in follows) continue
                val urls = uTags(ev).ifEmpty { aTags(ev).mapNotNull { byAddress[it] } }
                urls.toSet().forEach { who.getOrPut(it) { HashSet() }.add(author) }
            }
            return who.mapValues { it.value.size }
        }

        /**
         * The list the screen shows: every vetted mint, plus every recommended
         * one, most-recommended first, then the suggested ones, then by name.
         */
        fun merge(counts: Map<String, Int>): List<MintChoice> {
            val vetted = VETTED.associateBy { it.url }
            val all = (vetted.keys + counts.keys).map { url ->
                val base = vetted[url] ?: MintChoice(url, nameFromUrl(url))
                base.copy(followers = counts[url] ?: 0)
            }
            return all.sortedWith(
                compareByDescending<MintChoice> { it.followers }
                    .thenByDescending { it.suggested }
                    .thenBy { it.name.lowercase() },
            )
        }

        /** "mint.example.com" for a mint we know only by URL. */
        fun nameFromUrl(url: String): String =
            runCatching { java.net.URI(url).host }.getOrNull()?.removePrefix("www.") ?: url

        /** Name from NUT-06; sats when an active keyset uses unit "sat" (the engine's activeKeyset rule). */
        fun parseInfo(url: String, info: JsonObject, keysets: JsonObject): MintInfo {
            val name = info["name"]?.jsonPrimitive?.contentOrNull?.takeIf { it.isNotBlank() } ?: nameFromUrl(url)
            val sat = (keysets["keysets"] as? JsonArray).orEmpty().any { k ->
                val o = k as? JsonObject ?: return@any false
                o["unit"]?.jsonPrimitive?.contentOrNull == "sat" && o["active"]?.jsonPrimitive?.contentOrNull == "true"
            }
            return MintInfo(url, name, sat)
        }
    }
}
