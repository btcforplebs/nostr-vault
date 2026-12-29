package com.nostrvault.service

import android.util.Log
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.local.CredentialStore
import com.nostrvault.data.remote.LocalTls
import com.nostrvault.data.remote.RelayConnection
import com.nostrvault.data.remote.WebSocketClient
import com.nostrvault.data.remote.sendWhenOpen
import com.nostrvault.relay.vaultAuthRelayTag
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.serialization.json.*
import java.io.File
import java.io.FileInputStream
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import javax.inject.Inject
import javax.inject.Singleton

/**
 * Storage statistics and event count tracking service.
 *
 * Port of StatsService.swift.
 */
@Singleton
class StatsService @Inject constructor(
    private val configStore: ConfigStore,
    private val nostrService: NostrService,
) {
    companion object {
        private const val TAG = "StatsService"
        // Magic bytes for file type detection
        private val JPEG_MAGIC = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte())
        private val PNG_MAGIC = byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47)
        private val GIF_MAGIC = "GIF8".toByteArray()
        private val WEBP_MAGIC = "RIFF".toByteArray()

        /** The relay's real total in a counts map, alongside the kinds (iOS key -1). */
        const val TOTAL_KEY = -1

        /**
         * The kinds counted one by one: the "In your vault" groups and the
         * kinds "Other" names (iOS `VaultContents.countedKinds`).
         */
        val COUNTED_KINDS = listOf(
            0, 1, 3, 4, 5, 6, 7, 8, 9, 16, 20, 21, 22,
            1059, 1063, 1068, 1111, 1311, 1808,
            9734, 9735, 9802,
            10000, 10001, 10002, 10003, 10005, 10006, 10015, 10030, 10050, 10063,
            30000, 30001, 30002, 30003, 30008, 30009, 30023, 30024, 30030, 30078,
        )

        /**
         * Every endpoint the vault stores events on. An external relay folds
         * them onto one URL, so it is asked (and counted) once. A watch-only
         * owner can't AUTH, so /private and /chat are left out and the
         * counts cover the public endpoints (iOS `RelayCountSession.countable`).
         */
        internal fun countEndpoints(config: com.nostrvault.relay.HavenConfig, watchOnly: Boolean): List<String> =
            listOfNotNull(
                config.nostrURL,
                config.localRelayURL("inbox"),
                config.localRelayURL("private").takeUnless { watchOnly },
                config.localRelayURL("chat").takeUnless { watchOnly },
            ).distinct()

        /**
         * The owner has nothing to sign the counts AUTH with: not Amber, no
         * bunker, no local key. Asks about key material, like iOS
         * `RelayCounter.ownerCanAuth`, not the "browse" setup marker, which
         * settings can overwrite with "local" for an owner who still has no
         * key (disconnecting a signer, adding the owner's own npub as
         * view-only). The sources are the ones `resolveSecretKey` tries:
         * [ncryptsecPassword], whether the keychain password that decrypts
         * `ownerNcryptsec` is stored (an ncryptsec without it can't sign), and
         * [storedNsec], the owner's nsec in CredentialStore. Each is asked
         * only when nothing before it gave a key.
         */
        internal fun ownerIsWatchOnly(
            config: com.nostrvault.relay.HavenConfig,
            ncryptsecPassword: () -> Boolean,
            storedNsec: () -> Boolean,
        ): Boolean {
            when (config.effectiveSigningMode(config.ownerNpub)) {
                "amber", "nip46" -> return false
            }
            if (!config.ownerHexKey.isNullOrEmpty()) return false
            if (!config.ownerNcryptsec.isNullOrEmpty() && ncryptsecPassword()) return false
            return !storedNsec()
        }

        /** Shown where the counts would be for a watch-only owner (iOS `RelayCountSession.publicOnlyNote`). */
        const val PUBLIC_ONLY_NOTE = "Public events only. Add your key to count private ones."

        /**
         * What [perEndpoint] adds up to, and the sum to show. [needsAuth] says,
         * per endpoint, whether it answers only after the owner's login
         * (/private, /chat). When only those are missing, the public
         * endpoints' sum is still shown, marked [CountResult.PRIVATE_MISSING],
         * so one unsigned login no longer blanks every number.
         */
        internal fun mergeAnswered(perEndpoint: List<Map<Int, Int>?>, needsAuth: List<Boolean>): Pair<CountResult, Map<Int, Int>?> {
            mergeEndpointCounts(perEndpoint)?.let { return CountResult.COMPLETE to it }
            val missingPublic = perEndpoint.indices.any { perEndpoint[it] == null && !needsAuth.getOrElse(it) { false } }
            val answered = perEndpoint.filterNotNull()
            if (missingPublic || answered.isEmpty()) return CountResult.FAILED to null
            return CountResult.PRIVATE_MISSING to mergeEndpointCounts(answered)
        }

        /** Each endpoint's counts summed per key; null when there were none, or one did not answer. */
        internal fun mergeEndpointCounts(perEndpoint: List<Map<Int, Int>?>): Map<Int, Int>? {
            if (perEndpoint.isEmpty() || perEndpoint.any { it == null }) return null
            val merged = HashMap<Int, Int>()
            for (counts in perEndpoint) for ((kind, count) in counts!!) merged[kind] = (merged[kind] ?: 0) + count
            return merged
        }
        /**
         * The NIP-42 `relay` tag for an endpoint that answers COUNT only after
         * the owner's AUTH (/private, /chat), or null for one that doesn't.
         * Signed like DM's: the endpoint's `localRelayURL` through
         * vaultAuthRelayTag (wss://, haven-go's ServiceURL); the raw ws:// socket
         * address failed the owner AUTH. An external relay folds every path onto
         * one URL, so it never matches.
         */
        internal fun authRelayTag(config: com.nostrvault.relay.HavenConfig, relayUrl: String): String? {
            if (config.useExternalRelay) return null
            return listOf("private", "chat").mapNotNull { config.localRelayURL(it) }.firstOrNull { it == relayUrl }
                ?.let { config.vaultAuthRelayTag(it) }
        }

        /**
         * Runs the COUNTs on [client]. With [authRelayTag], the COUNTs wait for
         * the relay's challenge, the owner's AUTH ([signAuth]) and `OK true` on
         * that AUTH: the relay checks each message on its own, so a COUNT sent
         * right after AUTH can be checked before the login lands and come back
         * as 0. A refused AUTH, a NOTICE, an unsigned AUTH, a COUNT with no
         * number or a timeout all give null (couldn't count), never 0.
         */
        internal suspend fun countOver(
            client: RelayConnection,
            scope: CoroutineScope,
            kinds: List<Int>,
            yours: Pair<String, List<Int>>?,
            authRelayTag: String?,
            signAuth: suspend (relayTag: String, challenge: String) -> Pair<String, String>?,
            timeoutMs: Long = 20_000,
            alreadyAuthed: Boolean = false,
            keepOpen: Boolean = false,
        ): Pair<Map<Int, Int>, Map<Int, Int>>? {
            val author = yours?.first
            val results = ConcurrentHashMap<Int, Int>()
            val yourResults = ConcurrentHashMap<Int, Int>()
            val tag = UUID.randomUUID().toString().take(6)
            val subIdToKind = buildMap {
                put("count-total-$tag", TOTAL_KEY)
                for (kind in kinds) put("count-k$kind-$tag", kind)
            }
            val yourSubIdToKind = yours?.second.orEmpty().associateBy { "count-a$it-$tag" }

            return suspendCancellableCoroutine { cont ->
                val pending = ConcurrentHashMap.newKeySet<String>().apply {
                    addAll(subIdToKind.keys)
                    addAll(yourSubIdToKind.keys)
                }
                val completed = AtomicBoolean(false)
                val authStarted = AtomicBoolean(false)
                val authId = AtomicReference<String?>(null)
                var listener: Job? = null
                var timeout: Job? = null
                var asking: Job? = null

                fun finish(answer: Pair<Map<Int, Int>, Map<Int, Int>>?) {
                    if (!completed.compareAndSet(false, true)) return
                    listener?.cancel()
                    timeout?.cancel()
                    asking?.cancel()
                    // [keepOpen]: an answered, logged-in socket is kept for the next count.
                    if (!keepOpen || answer == null) client.disconnect()
                    cont.resume(answer) { _, _, _ -> }
                }

                val counts = subIdToKind.map { (subId, kind) ->
                    val filter = if (kind == TOTAL_KEY) "{}" else """{"kinds":[$kind]}"""
                    "[\"COUNT\",\"$subId\",$filter]"
                } + yourSubIdToKind.map { (subId, kind) ->
                    "[\"COUNT\",\"$subId\",{\"kinds\":[$kind],\"authors\":[\"$author\"]}]"
                }
                fun sendCounts() = counts.forEach { client.send(it) }

                // Undispatched so it subscribes before connect(): the flow keeps no
                // replay, and a reply (or the challenge) that lands first would be dropped.
                listener = scope.launch(start = CoroutineStart.UNDISPATCHED) {
                    client.messages.collect { msg ->
                        val parsed = try { Json.parseToJsonElement(msg).jsonArray } catch (_: Exception) { return@collect }
                        when ((parsed.getOrNull(0) as? JsonPrimitive)?.contentOrNull) {
                            "AUTH" -> {
                                val challenge = (parsed.getOrNull(1) as? JsonPrimitive)?.contentOrNull ?: return@collect
                                if (authRelayTag == null || !authStarted.compareAndSet(false, true)) return@collect
                                launch {
                                    val signed = signAuth(authRelayTag, challenge) ?: return@launch finish(null)
                                    authId.set(signed.first)
                                    client.send("[\"AUTH\",${signed.second}]")
                                }
                            }
                            "OK" -> {
                                val id = (parsed.getOrNull(1) as? JsonPrimitive)?.contentOrNull
                                if (id == null || id != authId.get()) return@collect
                                if ((parsed.getOrNull(2) as? JsonPrimitive)?.booleanOrNull == true) sendCounts() else finish(null)
                            }
                            // No subscription id, so it can't be tied to one COUNT: the route fails.
                            "NOTICE" -> finish(null)
                            "COUNT" -> {
                                val subId = (parsed.getOrNull(1) as? JsonPrimitive)?.contentOrNull ?: return@collect
                                val kind = subIdToKind[subId] ?: yourSubIdToKind[subId] ?: return@collect
                                val count = NostrService.countFrom(msg) ?: return@collect finish(null)
                                (if (subId in yourSubIdToKind) yourResults else results)[kind] = count
                                pending.remove(subId)
                                if (pending.isEmpty()) finish(results.toMap() to yourResults.toMap())
                            }
                        }
                    }
                }

                // [alreadyAuthed]: an open socket this owner logged in on before; no new AUTH.
                if (alreadyAuthed) {
                    sendCounts()
                } else {
                    client.connect()
                    if (authRelayTag == null) asking = client.sendWhenOpen(scope, counts)
                    if (completed.get()) asking?.cancel()
                }

                timeout = scope.launch {
                    delay(timeoutMs)
                    finish(null)
                }

                cont.invokeOnCancellation {
                    listener?.cancel()
                    timeout?.cancel()
                    asking?.cancel()
                    client.disconnect()
                }
            }
        }
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val json = Json { ignoreUnknownKeys = true }

    // ── Observable state ──────────────────────────────────────────────

    private val _storageSize = MutableStateFlow(0L)
    val storageSize: StateFlow<Long> = _storageSize.asStateFlow()

    private val _blossomSize = MutableStateFlow(0L)
    val blossomSize: StateFlow<Long> = _blossomSize.asStateFlow()

    private val _cacheSize = MutableStateFlow(0L)
    val cacheSize: StateFlow<Long> = _cacheSize.asStateFlow()

    private val _thumbnailSize = MutableStateFlow(0L)
    val thumbnailSize: StateFlow<Long> = _thumbnailSize.asStateFlow()

    private val _loadedEventsCount = MutableStateFlow(0)
    val loadedEventsCount: StateFlow<Int> = _loadedEventsCount.asStateFlow()

    private val _isUpdatingCount = MutableStateFlow(false)
    val isUpdatingCount: StateFlow<Boolean> = _isUpdatingCount.asStateFlow()

    // Per-kind counts
    private val _kindCounts = MutableStateFlow<Map<Int, Int>>(emptyMap())
    val kindCounts: StateFlow<Map<Int, Int>> = _kindCounts.asStateFlow()

    /** Per-kind counts of one account's own events (`authors`), with that account's hex key. */
    data class YourCounts(val author: String, val byKind: Map<Int, Int>)

    /** The last [YourCounts] counted; null until a count with an author is published. */
    private val _yourKindCounts = MutableStateFlow<YourCounts?>(null)
    val yourKindCounts: StateFlow<YourCounts?> = _yourKindCounts.asStateFlow()

    // Baseline tracking
    var baseDbCount = 0
        private set
    var baseRelayNotesStored = 0
        private set

    // ══════════════════════════════════════════════════════════════════
    // Storage stats
    // ══════════════════════════════════════════════════════════════════

    fun refreshStats() {
        scope.launch(Dispatchers.IO) {
            val config = configStore.config.value
            val relayDir = config.relayDataDir

            if (relayDir != null) {
                val dbSize = calculateSize(File(relayDir))
                withContext(Dispatchers.Main.immediate) { _storageSize.value = dbSize }
            }

            val blossomDir = config.relayDataDir?.let { "$it/${config.blossomPath}" }
            if (blossomDir != null) {
                val bSize = calculateSize(File(blossomDir))
                withContext(Dispatchers.Main.immediate) { _blossomSize.value = bSize }
            }

            val cacheDir = config.appSupportDir?.let { "$it/media_cache" }
            if (cacheDir != null) {
                val cSize = calculateSize(File(cacheDir))
                withContext(Dispatchers.Main.immediate) { _cacheSize.value = cSize }
            }

            val thumbDir = config.appSupportDir?.let { "$it/thumbnails" }
            if (thumbDir != null) {
                val tSize = calculateSize(File(thumbDir))
                withContext(Dispatchers.Main.immediate) { _thumbnailSize.value = tSize }
            }
        }
    }

    /** [Companion.ownerIsWatchOnly] for [config], with the owner's keychain password and stored nsec looked up. */
    fun ownerIsWatchOnly(config: com.nostrvault.relay.HavenConfig): Boolean =
        Companion.ownerIsWatchOnly(
            config,
            ncryptsecPassword = {
                runCatching {
                    config.ownerNpub.isNotEmpty() && CredentialStore.getKeychainPassword(config.ownerNpub) != null
                }.getOrDefault(false)
            },
            storedNsec = {
                runCatching {
                    nostrService.ownerHexPubkey.isNotEmpty() && CredentialStore.getNsec(nostrService.ownerHexPubkey) != null
                }.getOrDefault(false)
            },
        )

    /**
     * Fetch event counts by kind from every endpoint the vault stores events
     * on (outbox, `/inbox`, `/private`, `/chat`), plus one `{}` COUNT per
     * endpoint for the real total. Port of iOS `fetchCountsByKind`: when a
     * public endpoint does not answer, nothing is published. When only
     * /private or /chat is missing (its login wasn't signed), the public sum
     * is published as [CountResult.PRIVATE_MISSING], unless a complete count
     * is already showing: that one is kept rather than dropped to a part.
     * The login is signed silently unless [allowSignerPrompt] (a tap on
     * "approve"), which lets the signer show its approval screen. With [author] (hex), [yourKinds] are also
     * counted for that account alone, into [yourKindCounts] tagged with
     * [author]; without one, [yourKindCounts] is left untouched. Readers
     * must check its author against the active account: a count that
     * finishes after an account switch still carries the old author.
     *
     * @return how the count came out ([CountResult]).
     */
    suspend fun fetchCountsByKind(
        author: String? = null,
        yourKinds: Collection<Int> = emptyList(),
        allowSignerPrompt: Boolean = false,
    ): CountResult {
        _isUpdatingCount.value = true

        return withContext(Dispatchers.IO) {
            val config = configStore.config.value
            val relayUrls = countEndpoints(config, ownerIsWatchOnly(config))
            val perEndpoint = coroutineScope {
                relayUrls.map { url ->
                    async { fetchKindCounts(url, COUNTED_KINDS, author?.let { it to yourKinds.toList() }, allowSignerPrompt) }
                }.awaitAll()
            }
            val needsAuth = relayUrls.map { authRelayTag(config, it) != null }
            val (result, merged) = mergeAnswered(perEndpoint.map { it?.first }, needsAuth)
            val yours = mergeAnswered(perEndpoint.map { it?.second }, needsAuth).second
            if (result != CountResult.COMPLETE) Log.w(TAG, "Counts $result")

            withContext(Dispatchers.Main.immediate) {
                val publish = merged != null && yours != null &&
                    (result == CountResult.COMPLETE || !countsComplete)
                if (publish) {
                    _kindCounts.value = merged!!.filterKeys { it != TOTAL_KEY }
                    if (author != null) _yourKindCounts.value = YourCounts(author, yours!!)
                    _loadedEventsCount.value = merged[TOTAL_KEY] ?: 0
                    countsComplete = result == CountResult.COMPLETE
                }
                _isUpdatingCount.value = false
            }
            result
        }
    }

    /** How a count over every endpoint came out. */
    enum class CountResult {
        /** Every endpoint answered. */
        COMPLETE,
        /** Every public endpoint answered; /private or /chat did not (its login was not signed or not accepted). */
        PRIVATE_MISSING,
        /** A public endpoint did not answer, or nothing did. */
        FAILED,
    }

    /** Whether the counts showing came from every endpoint (main thread). */
    private var countsComplete = false

    /**
     * One COUNT per kind plus one `{}` total (under [TOTAL_KEY]) over a
     * single connection, and with [yours] (author hex, kinds) one more per
     * kind for that account (the second map). Null unless every request was
     * answered in time. /private and /chat answer COUNT only after the owner's
     * NIP-42 AUTH, so there the COUNTs wait for it; see [countOver].
     */
    private suspend fun fetchKindCounts(
        relayUrl: String,
        kinds: List<Int>,
        yours: Pair<String, List<Int>>?,
        allowSignerPrompt: Boolean = false,
    ): Pair<Map<Int, Int>, Map<Int, Int>>? {
        val signAuth: suspend (String, String) -> Pair<String, String>? =
            { tag, challenge -> signOwnerAuth(tag, challenge, silentOnly = !allowSignerPrompt) }
        val relayTag = authRelayTag(configStore.config.value, relayUrl)
        if (relayTag == null) {
            val client = WebSocketClient(url = relayUrl, scope = scope, trustLocalhost = isLocalhost(relayUrl))
            return countOver(client, scope, kinds, yours, authRelayTag = null, signAuth = signAuth)
        }
        // /private and /chat: reuse the socket the owner already logged in on,
        // so each Vault tab visit doesn't sign two more AUTHs (and on a
        // remote signer, make two more requests).
        val key = "${nostrService.ownerHexPubkey}|$relayUrl"
        val open = authedCountSockets.remove(key)
            ?.takeIf { it.connectionState.value == WebSocketClient.ConnectionState.CONNECTED }
        val client = open ?: WebSocketClient(
            url = relayUrl, scope = scope, trustLocalhost = isLocalhost(relayUrl), autoReconnect = false,
        )
        val answer = countOver(
            client = client,
            scope = scope,
            kinds = kinds,
            yours = yours,
            authRelayTag = relayTag,
            signAuth = signAuth,
            alreadyAuthed = open != null,
            keepOpen = true,
        )
        if (answer != null) authedCountSockets.put(key, client)?.takeIf { it !== client }?.disconnect()
        return answer
    }

    /** Count sockets the owner is logged in on (NIP-42), by "owner|url"; see [fetchKindCounts]. */
    private val authedCountSockets = ConcurrentHashMap<String, RelayConnection>()

    /**
     * The owner's kind-22242 AUTH for [challenge], as (event id, event JSON),
     * or null when the owner can't sign (watch-only, signer not connected).
     * Same as DM's /chat AUTH (DMServiceListening.handleAuthChallenge).
     */
    private suspend fun signOwnerAuth(relayTag: String, challenge: String, silentOnly: Boolean = true): Pair<String, String>? {
        val event = try {
            nostrService.signEventAsync(
                kind = 22242,
                content = "",
                tags = listOf(listOf("relay", relayTag), listOf("challenge", challenge)),
                forceOwner = true,
                // Runs on every resume: never open Amber's approval screen for
                // it, unless the owner tapped "approve" ([fetchCountsByKind]).
                silentOnly = silentOnly,
            )
        } catch (e: Exception) {
            Log.w(TAG, "Counts AUTH not signed: ${e.message}")
            null
        } ?: return null
        return event.id to EventPublisher.serializeSignedEvent(event)
    }

    // ══════════════════════════════════════════════════════════════════
    // Blossom blob listing
    // ══════════════════════════════════════════════════════════════════

    /** One client per kind of server for every `/list`, so connections are reused. */
    private val listClient by lazy {
        okhttp3.OkHttpClient.Builder()
            .connectTimeout(10, java.util.concurrent.TimeUnit.SECONDS)
            .readTimeout(10, java.util.concurrent.TimeUnit.SECONDS)
            .build()
    }

    /** This device's relay and LAN relays; shares [listClient]'s connection pool. */
    private val localListClient by lazy { listClient.newBuilder().applyLocalhostTrust().build() }

    suspend fun fetchBlobList(pubkey: String): List<BlobDescriptor> =
        fetchBlobList(pubkey, configStore.config.value.localBlossomBaseURL)

    /**
     * List the blobs a server holds for [pubkey] via the Blossom `/list/<pubkey>`
     * endpoint. [baseUrl] may be the local relay (wss/ws) or an external mirror (https).
     */
    suspend fun fetchBlobList(pubkey: String, baseUrl: String?): List<BlobDescriptor> = blobListOrNull(pubkey, baseUrl).orEmpty()

    /** [fetchBlobList], but null when the server didn't give a list (no answer, an error, not a list). */
    suspend fun blobListOrNull(pubkey: String, baseUrl: String?): List<BlobDescriptor>? = withContext(Dispatchers.IO) {
        val resolvedBase = baseUrl ?: return@withContext emptyList()
        val httpUrl = wsToHttp(resolvedBase)

        try {
            val request = okhttp3.Request.Builder()
                .url("$httpUrl/list/$pubkey")
                .get()
                .build()

            val client = if (isLocalhost(resolvedBase)) localListClient else listClient
            val body = client.newCall(request).execute().use { response ->
                if (!response.isSuccessful) null else response.body?.string()
            } ?: return@withContext null
            json.decodeFromString<List<BlobDescriptor>>(body)
        } catch (e: Exception) {
            Log.w(TAG, "Blob list fetch failed: ${e.message}")
            null
        }
    }

    // ══════════════════════════════════════════════════════════════════
    // File utilities
    // ══════════════════════════════════════════════════════════════════

    fun calculateSize(directory: File): Long {
        if (!directory.exists()) return 0L
        var total = 0L
        directory.walkTopDown().forEach { file ->
            if (file.isFile) {
                total += file.length()
            }
        }
        return total
    }

    fun calculateCacheBreakdown(relayDir: String): CacheBreakdown {
        val dir = File(relayDir)
        if (!dir.exists()) return CacheBreakdown()

        var imageCount = 0; var imageSize = 0L
        var videoCount = 0; var videoSize = 0L
        var otherCount = 0; var otherSize = 0L
        var oldestDate = Long.MAX_VALUE
        var newestDate = 0L

        dir.walkTopDown().forEach { file ->
            if (!file.isFile) return@forEach
            val size = file.length()
            val modified = file.lastModified()

            if (modified < oldestDate) oldestDate = modified
            if (modified > newestDate) newestDate = modified

            when (detectFileType(file)) {
                FileType.IMAGE -> { imageCount++; imageSize += size }
                FileType.VIDEO -> { videoCount++; videoSize += size }
                else -> { otherCount++; otherSize += size }
            }
        }

        return CacheBreakdown(
            imageCount = imageCount, imageSize = imageSize,
            videoCount = videoCount, videoSize = videoSize,
            otherCount = otherCount, otherSize = otherSize,
            oldestDate = if (oldestDate == Long.MAX_VALUE) null else oldestDate,
            newestDate = if (newestDate == 0L) null else newestDate,
        )
    }

    fun detectFileType(file: File): FileType {
        if (!file.exists() || file.length() < 4) return FileType.OTHER

        try {
            val header = ByteArray(12)
            FileInputStream(file).use { it.read(header) }

            return when {
                header.startsWith(JPEG_MAGIC) -> FileType.IMAGE
                header.startsWith(PNG_MAGIC) -> FileType.IMAGE
                header.startsWith(GIF_MAGIC) -> FileType.IMAGE
                header.startsWith(WEBP_MAGIC) && header.size >= 12 &&
                    header[8] == 'W'.code.toByte() && header[9] == 'E'.code.toByte() &&
                    header[10] == 'B'.code.toByte() && header[11] == 'P'.code.toByte() -> FileType.IMAGE
                // MP4/MOV: check for ftyp box
                header.size >= 8 && String(header, 4, 4) == "ftyp" -> FileType.VIDEO
                // WebM/MKV: check EBML header
                header[0] == 0x1A.toByte() && header[1] == 0x45.toByte() -> FileType.VIDEO
                else -> FileType.OTHER
            }
        } catch (e: Exception) {
            return FileType.OTHER
        }
    }

    // ── Combined fetch for DashboardScreen ─────────────────────────────

    suspend fun fetchStats(): StatsSnapshot {
        refreshStats()
        fetchCountsByKind()

        val counts = _kindCounts.value
        return StatsSnapshot(
            totalEvents = _loadedEventsCount.value,
            noteCount = (counts[1] ?: 0) + (counts[30023] ?: 0),
            dmCount = (counts[4] ?: 0) + (counts[1059] ?: 0),
            mediaFileCount = counts[1063] ?: 0,
            formattedTotalSize = formatSize(_storageSize.value + _blossomSize.value),
            formattedMediaSize = formatSize(_blossomSize.value),
        )
    }

    // ── Formatting ────────────────────────────────────────────────────

    fun formatSize(bytes: Long): String {
        return when {
            bytes < 1024 -> "$bytes B"
            bytes < 1024 * 1024 -> "%.1f KB".format(bytes / 1024.0)
            bytes < 1024 * 1024 * 1024 -> "%.1f MB".format(bytes / (1024.0 * 1024))
            else -> "%.2f GB".format(bytes / (1024.0 * 1024 * 1024))
        }
    }

    val formattedStorageSize: String get() = formatSize(_storageSize.value)
    val formattedBlossomSize: String get() = formatSize(_blossomSize.value)
    val formattedCacheSize: String get() = formatSize(_cacheSize.value)
    val formattedThumbnailSize: String get() = formatSize(_thumbnailSize.value)

    private fun ByteArray.startsWith(prefix: ByteArray): Boolean {
        if (size < prefix.size) return false
        for (i in prefix.indices) {
            if (this[i] != prefix[i]) return false
        }
        return true
    }

    private fun isLocalhost(url: String): Boolean {
        val lower = url.lowercase()
        return lower.contains("localhost") || lower.contains("127.0.0.1") || lower.contains("0.0.0.0")
    }

    /** Convert wss:// to https:// and ws:// to http:// for HTTP requests. */
    private fun wsToHttp(url: String): String = url
        .replace("wss://", "https://")
        .replace("ws://", "http://")

    /** This device's relay and LAN relays: trust follows [LocalTls]. */
    private fun okhttp3.OkHttpClient.Builder.applyLocalhostTrust(): okhttp3.OkHttpClient.Builder {
        return with(LocalTls) { localTrust() }
    }
}

// ── Supporting types ──────────────────────────────────────────────

enum class FileType { IMAGE, VIDEO, OTHER }

data class CacheBreakdown(
    val imageCount: Int = 0,
    val imageSize: Long = 0L,
    val videoCount: Int = 0,
    val videoSize: Long = 0L,
    val otherCount: Int = 0,
    val otherSize: Long = 0L,
    val oldestDate: Long? = null,
    val newestDate: Long? = null,
)

data class StatsSnapshot(
    val totalEvents: Int,
    val noteCount: Int,
    val dmCount: Int,
    val mediaFileCount: Int,
    val formattedTotalSize: String,
    val formattedMediaSize: String,
)

@kotlinx.serialization.Serializable
data class BlobDescriptor(
    val url: String? = null,
    val sha256: String? = null,
    val size: Long? = null,
    val type: String? = null,
    val uploaded: Long? = null,
)
