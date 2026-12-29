package com.nostrvault.service

import android.content.Context
import android.util.Log
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.Draft
import com.nostrvault.data.model.DraftEvents
import com.nostrvault.data.model.DraftRelays
import com.nostrvault.data.model.DraftStore
import com.nostrvault.data.remote.WebSocketClient
import com.nostrvault.relay.HavenBridge
import com.nostrvault.relay.RelayForegroundService
import com.nostrvault.relay.vaultAuthRelayTag
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import java.io.File
import javax.inject.Inject
import javax.inject.Singleton

/**
 * Manages locally saved note drafts with file-based persistence.
 *
 * Drafts are stored as JSON on disk for offline access. When the relay
 * becomes available, queued drafts are synced as kind 31234 parameterized
 * replaceable events to the /private endpoint, and the relay's drafts are
 * pulled back and merged in, so a draft saved on iOS or the Mac shows here.
 * iOS: DraftService.swift.
 */
@Singleton
class DraftService @Inject constructor(
    @ApplicationContext private val context: Context,
    private val configStore: ConfigStore,
    private val nostrService: NostrService,
    private val cipher: DraftSelfCipher,
) {
    companion object {
        private const val TAG = "DraftService"
        private const val DRAFTS_FILENAME = "drafts.json"
    }

    private val json = Json { ignoreUnknownKeys = true; prettyPrint = true }
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    private val _drafts = MutableStateFlow<List<Draft>>(emptyList())
    /** Every saved draft on the device, for every account. */
    val allDrafts: StateFlow<List<Draft>> = _drafts.asStateFlow()

    /** The active account's drafts (iOS `draftsForActiveAccount`). */
    val drafts: StateFlow<List<Draft>> = combine(_drafts, configStore.activeAccountHexPubkey) { all, account ->
        DraftEvents.forAccount(all, account)
    }.stateIn(scope, SharingStarted.Eagerly, emptyList())

    private val fetchMutex = kotlinx.coroutines.sync.Mutex()
    /** Drafts already opened, by event id; only touched under [fetchMutex]. */
    private val openedDrafts = mutableMapOf<String, DraftEvents.Opened>()
    @OptIn(ExperimentalCoroutinesApi::class)
    private val diskWriter = Dispatchers.IO.limitedParallelism(1)

    /** IDs of drafts that haven't been synced to the relay yet. */
    private val pendingSyncQueue = java.util.Collections.synchronizedSet(mutableSetOf<String>())

    /**
     * Coordinates of drafts deleted here whose kind 5 the relay hasn't
     * confirmed. Kept on disk and sent when the relay is next ready (iOS
     * pendingDeletes); until then a fetch must not bring the draft back.
     */
    private val pendingDeletes = java.util.Collections.synchronizedSet(mutableSetOf<String>())

    /** "id@updatedAt" of drafts being signed and sent now: the same version isn't signed twice. */
    private val syncsInFlight = java.util.Collections.synchronizedSet(mutableSetOf<String>())

    /** Ids deleted this run. A fetch already in flight may still return them. */
    private val deletedThisRun = java.util.Collections.synchronizedSet(mutableSetOf<String>())

    init {
        loadFromDisk()
        observeRelayReady()
    }

    // ── Public API ────────────────────────────────────────────────

    /**
     * Save or update a draft. If a draft with the same ID exists it is replaced.
     * Persists to disk immediately. [syncToRelay] false keeps it on the device
     * only, unsigned: the composer's typing autosave, which would otherwise
     * ask the signer (an Amber prompt) on every pause. [syncDraft] sends it later.
     * A save without chosen relays keeps the ones the draft already has ([DraftRelays.merged]).
     */
    fun saveDraft(draft: Draft, syncToRelay: Boolean = true): Draft {
        val owner = draft.pubkey.ifEmpty { configStore.activeAccountHexPubkey.value }
        val stamped = draft.copy(pubkey = owner, updatedAt = System.currentTimeMillis())
        var updated = stamped
        // update, not read-then-write: relays a fetch merges in meanwhile are kept.
        val current = _drafts.updateAndGet { all ->
            val old = all.firstOrNull { it.id == stamped.id }
            updated = stamped.copy(targetRelays = DraftRelays.merged(DraftRelays.of(stamped), old?.let(DraftRelays::of)))
            if (old == null) listOf(updated) + all else all.map { if (it.id == stamped.id) updated else it }
        }
        deletedThisRun.remove(updated.id)
        persistToDisk(current)
        pendingSyncQueue.add(updated.id)
        if (syncToRelay) trySyncDraft(updated)
        return updated
    }

    /**
     * Sends a draft saved with `syncToRelay = false` to the relay: one sign.
     * Nothing when it is gone or already sent.
     */
    fun syncDraft(draftId: String) {
        if (draftId !in pendingSyncQueue) return
        findDraft(draftId)?.let { trySyncDraft(it) }
    }

    /**
     * A post went out: delete its draft, unless the draft was saved again
     * after [sentVersion] (the `updatedAt` of the copy that was sent). It can
     * be reopened from Drafts and edited while the post is still sending, and
     * those edits are newer work, not the post. Null deletes whatever is there.
     */
    fun deleteSentDraft(draftId: String, sentVersion: Long?) {
        if (savedSince(draftId, sentVersion)) return
        deleteDraft(draftId)
    }

    /**
     * A post was taken back before it went out (Cancel, Edit, or a newer
     * post): put [sent] back as its draft, unless the draft was saved again
     * after [sentVersion]. Edits made in the undo window are newer than the
     * post and stay, the same rule as [deleteSentDraft]. Null puts it back.
     */
    fun restoreWithdrawnDraft(sent: Draft, sentVersion: Long?) {
        if (savedSince(sent.id, sentVersion)) return
        saveDraft(sent)
    }

    /** True when the draft on disk was saved after [version]. */
    private fun savedSince(draftId: String, version: Long?): Boolean {
        val current = findDraft(draftId) ?: return false
        return version != null && current.updatedAt > version
    }

    /**
     * Delete a draft by ID. Removes from disk and attempts relay deletion.
     */
    fun deleteDraft(draftId: String) {
        val owner = findDraft(draftId)?.pubkey?.ifEmpty { null }
            ?: configStore.activeAccountHexPubkey.value
        // update, not read-then-write: what a fetch merges into other drafts meanwhile is kept.
        val current = _drafts.updateAndGet { all -> all.filterNot { it.id == draftId } }
        deletedThisRun.add(draftId)
        pendingSyncQueue.remove(draftId)
        val coordinate = DraftEvents.coordinate(owner, draftId)
        if (owner.isNotEmpty()) pendingDeletes.add(coordinate)
        persistToDisk(current)
        if (owner.isNotEmpty()) tryDeleteFromRelay(coordinate)
    }

    /**
     * Find a draft by ID.
     */
    fun findDraft(draftId: String): Draft? {
        return _drafts.value.find { it.id == draftId }
    }

    /**
     * Reload drafts from disk (e.g. after account switch).
     */
    fun reload() {
        loadFromDisk()
    }

    // ── Persistence ───────────────────────────────────────────────

    private fun draftsFile(): File = File(context.filesDir, DRAFTS_FILENAME)

    private fun loadFromDisk() {
        try {
            val file = draftsFile()
            if (file.exists()) {
                val store: DraftStore = json.decodeFromString(file.readText())
                _drafts.value = store.drafts
                    .map { it.copy(targetRelays = DraftRelays.of(it)) }
                    .sortedByDescending { it.updatedAt }
                pendingDeletes.clear()
                pendingDeletes.addAll(store.pendingDeletes)
            }
        } catch (e: Exception) {
            Log.e(TAG, "Failed to load drafts from disk", e)
            // The next autosave would write only the draft being typed and
            // erase every other draft: move the unreadable file aside first.
            val file = draftsFile()
            if (file.exists()) {
                val aside = File(context.filesDir, "$DRAFTS_FILENAME.unreadable-${System.currentTimeMillis()}")
                if (!file.renameTo(aside)) Log.e(TAG, "Could not move unreadable drafts file aside")
            }
        }
    }

    private fun persistToDisk(drafts: List<Draft>) {
        // One writer at a time, in call order, so an older list never lands
        // after a newer one; temp file + rename so a crash can't leave half a file.
        scope.launch(diskWriter) {
            try {
                val store = DraftStore(drafts = drafts, pendingDeletes = synchronized(pendingDeletes) { pendingDeletes.toList() })
                val file = draftsFile()
                val tmp = File(context.filesDir, "$DRAFTS_FILENAME.tmp")
                tmp.writeText(json.encodeToString(store))
                if (!tmp.renameTo(file)) {
                    tmp.delete()
                    Log.e(TAG, "Failed to replace drafts file")
                }
            } catch (e: Exception) {
                Log.e(TAG, "Failed to persist drafts to disk", e)
            }
        }
    }

    // ── Relay Sync ────────────────────────────────────────────────

    /**
     * Attempt to sync a single draft to the /private relay endpoint
     * as a kind 31234 parameterized replaceable event.
     */
    private fun trySyncDraft(draft: Draft, background: Boolean = false) {
        if (!RelayForegroundService.readyForConnections.value) return
        // The embedded /private relay is owner-only; an external relay may
        // not be, so drafts stay queued on the device.
        if (configStore.config.value.useExternalRelay) return
        // Signing uses the active account: another account's draft waits
        // until that account is active again.
        if (draft.pubkey.isNotEmpty() && draft.pubkey != configStore.activeAccountHexPubkey.value) return
        // Leaving the composer right after it went to the background (or the
        // signer app opening) asks again while the first sign is still out.
        val version = "${draft.id}@${draft.updatedAt}"
        if (!syncsInFlight.add(version)) return

        scope.launch {
            try {
                // NIP-37: text, reply and quote go NIP-44 encrypted to the
                // author's own key, in iOS's tag shape inside; only d and k
                // outside. No encryption, nothing sent: it stays queued.
                val me = configStore.activeAccountHexPubkey.value
                // [background] (the re-save after a fetch, no one tapping):
                // Amber only if it can without asking; else it waits queued.
                val sealed = DraftEvents.seal(draft.content, DraftEvents.tagsToSave(draft), draft.updatedAt) {
                    cipher.encrypt(it, me, silentOnly = background)
                } ?: return@launch
                val event = nostrService.signEventAsync(
                    kind = DraftEvents.KIND,
                    content = sealed.content,
                    tags = sealed.tags,
                    silentOnly = background,
                )
                // A newer save while this one was out still has to go.
                if (event != null && postToPrivateRelay(event) && findDraft(draft.id)?.updatedAt == draft.updatedAt) {
                    pendingSyncQueue.remove(draft.id)
                }
            } catch (e: Exception) {
                Log.e(TAG, "Failed to sync draft ${draft.id} to relay", e)
            } finally {
                syncsInFlight.remove(version)
            }
        }
    }

    /**
     * Delete a draft from the relay by publishing a kind 5 deletion event
     * referencing the draft's d-tag.
     */
    private fun tryDeleteFromRelay(coordinate: String) {
        if (!RelayForegroundService.readyForConnections.value) return
        if (configStore.config.value.useExternalRelay) return // see trySyncDraft
        scope.launch { sendDelete(coordinate) }
    }

    /** Sends one queued delete; it leaves the queue only once the relay says OK. */
    private suspend fun sendDelete(coordinate: String) {
        // Signed by the active account, so another account's delete waits for it.
        if (!coordinate.startsWith("${DraftEvents.KIND}:${configStore.activeAccountHexPubkey.value}:")) return
        try {
            // Cleanup, not a tap: one try. Unsigned, it stays queued for the next relay start.
            val event = nostrService.signEventAsync(kind = 5, content = "", tags = listOf(listOf("a", coordinate)), background = true)
            if (event != null && postToPrivateRelay(event)) {
                pendingDeletes.remove(coordinate)
                persistToDisk(_drafts.value)
            }
        } catch (e: Exception) {
            Log.e(TAG, "Failed to delete draft $coordinate from relay", e)
        }
    }

    /**
     * Posts [event] to the local /private relay and waits for its OK (iOS
     * postEventToPrivateRelayConfirmed). False when it was refused or the
     * relay didn't answer in 5s.
     */
    private suspend fun postToPrivateRelay(event: NostrEvent): Boolean {
        val config = configStore.config.value
        if (config.useExternalRelay) return false // see trySyncDraft
        val privateUrl = config.localRelayURL("private") ?: return false
        return try {
            coroutineScope {
                val client = WebSocketClient(url = privateUrl, scope = this, autoReconnect = false)
                try {
                    withTimeoutOrNull(5_000) {
                        // Listen before connecting; the flow does not replay.
                        val answer = async(start = CoroutineStart.UNDISPATCHED) {
                            client.messages.mapNotNull { okFor(it, event.id) }.first()
                        }
                        client.connect()
                        client.connectionState.first { it == WebSocketClient.ConnectionState.CONNECTED }
                        client.send("[\"EVENT\",${serializeEvent(event)}]")
                        answer.await()
                    } ?: false
                } finally {
                    client.disconnect()
                }
            }
        } catch (e: Exception) {
            Log.e(TAG, "Failed to post to /private relay", e)
            false
        }
    }

    /** `["OK", id, accepted, …]` for [eventId]: whether it was accepted; null for any other message. */
    private fun okFor(message: String, eventId: String): Boolean? = runCatching {
        val arr = json.parseToJsonElement(message).jsonArray
        if (arr.getOrNull(0)?.jsonPrimitive?.contentOrNull != "OK") return@runCatching null
        if (arr.getOrNull(1)?.jsonPrimitive?.contentOrNull != eventId) return@runCatching null
        arr.getOrNull(2)?.jsonPrimitive?.contentOrNull == "true"
    }.getOrNull()

    /**
     * When the relay becomes ready, flush any pending drafts that haven't
     * been synced yet.
     */
    private fun observeRelayReady() {
        scope.launch {
            RelayForegroundService.readyForConnections
                .filter { it }
                .collect {
                    // Deletes first, so the fetch can't bring a deleted draft back (iOS order).
                    synchronized(pendingDeletes) { pendingDeletes.toList() }.forEach { sendDelete(it) }
                    flushPendingQueue()
                    fetchFromRelay()
                }
        }
    }

    /**
     * Pull the active account's drafts from /private and merge them in:
     * the newer copy of each wins, local-only drafts stay. The relay asks
     * for NIP-42 AUTH before it answers a query, as on iOS. Also called when
     * the composer or the Drafts screen opens.
     */
    fun refreshFromRelay() {
        scope.launch { fetchFromRelay() }
    }

    private suspend fun fetchFromRelay() {
        if (!RelayForegroundService.readyForConnections.value) return
        val config = configStore.config.value
        if (config.useExternalRelay) return // see trySyncDraft
        val url = config.localRelayURL("private") ?: return
        val account = configStore.activeAccountHexPubkey.value
        if (account.isEmpty()) return
        if (!fetchMutex.tryLock()) return
        try {
            val events = queryDrafts(url, account) ?: return
            if (configStore.activeAccountHexPubkey.value != account) return
            // Opened here, after the socket is closed. One that can't be opened is left out.
            val (fetched, plaintext) = DraftEvents.openAll(events, openedDrafts) { cipher.decrypt(it, account) }
            if (configStore.activeAccountHexPubkey.value != account) return
            val deleted = synchronized(pendingDeletes) { pendingDeletes.map(DraftEvents::idOf) }.toSet() +
                synchronized(deletedThisRun) { deletedThisRun.toSet() }
            val before = _drafts.value
            // update, not read-then-write: an autosave landing meanwhile is kept.
            val merged = _drafts.updateAndGet { DraftEvents.merge(it, fetched, deleted) }
            if (merged != before) persistToDisk(merged)
            // Old plaintext drafts on the relay are replaced once by an
            // encrypted copy (same d tag): the newer of the two copies.
            for (id in plaintext - deleted) findDraft(id)?.let { trySyncDraft(it, background = true) }
        } catch (e: Exception) {
            Log.e(TAG, "Failed to fetch drafts from relay", e)
        } finally {
            fetchMutex.unlock()
        }
    }

    /** The account's kind 31234 events on [url], unopened, or null if the relay didn't answer in time. */
    private suspend fun queryDrafts(url: String, account: String): List<DraftEvents.Fetched>? = coroutineScope {
        val client = WebSocketClient(url = url, scope = this, autoReconnect = false)
        val found = java.util.Collections.synchronizedList(mutableListOf<DraftEvents.Fetched>())
        val subId = "drafts-${java.util.UUID.randomUUID().toString().take(8)}"
        val req = "[\"REQ\",\"$subId\",{\"kinds\":[${DraftEvents.KIND}],\"authors\":[\"$account\"]}]"
        try {
            withTimeoutOrNull(10_000) {
                val done = CompletableDeferred<Unit>()
                val authId = java.util.concurrent.atomic.AtomicReference<String?>(null)
                // Undispatched: the relay's AUTH challenge can arrive as soon as it connects.
                val collector = launch(start = CoroutineStart.UNDISPATCHED) {
                    client.messages.collect { msg ->
                        val arr = runCatching { json.parseToJsonElement(msg).jsonArray }.getOrNull() ?: return@collect
                        when (arr.getOrNull(0)?.jsonPrimitive?.contentOrNull) {
                            "AUTH" -> {
                                val challenge = arr.getOrNull(1)?.jsonPrimitive?.contentOrNull ?: return@collect
                                launch { authenticate(client, url, challenge, authId) }
                            }
                            // Ask again once the relay has taken the AUTH: sent
                            // together, the REQ can be checked before it lands.
                            "OK" -> if (authId.get() != null && arr.getOrNull(1)?.jsonPrimitive?.contentOrNull == authId.get()) {
                                client.send(req)
                            }
                            "EVENT" -> {
                                if (arr.getOrNull(1)?.jsonPrimitive?.contentOrNull != subId) return@collect
                                val obj = arr.getOrNull(2)?.jsonObject ?: return@collect
                                if (!HavenBridge.verifyEvent(obj.toString())) return@collect
                                val pubkey = obj["pubkey"]?.jsonPrimitive?.contentOrNull ?: return@collect
                                if (pubkey != account || obj["kind"]?.jsonPrimitive?.contentOrNull != "${DraftEvents.KIND}") return@collect
                                val tags = obj["tags"]?.jsonArray?.map { t -> t.jsonArray.map { it.jsonPrimitive.contentOrNull ?: "" } }
                                    ?: emptyList()
                                found.add(
                                    DraftEvents.Fetched(
                                        id = obj["id"]?.jsonPrimitive?.contentOrNull ?: return@collect,
                                        content = obj["content"]?.jsonPrimitive?.contentOrNull ?: "",
                                        pubkey = pubkey,
                                        tags = tags,
                                        createdAt = obj["created_at"]?.jsonPrimitive?.longOrNull ?: return@collect,
                                    ),
                                )
                            }
                            "EOSE" -> if (arr.getOrNull(1)?.jsonPrimitive?.contentOrNull == subId) done.complete(Unit)
                            // "auth-required:" before AUTH lands; the REQ is sent again after it.
                            "CLOSED" -> {
                                val reason = arr.getOrNull(2)?.jsonPrimitive?.contentOrNull.orEmpty()
                                if (!reason.startsWith("auth-required")) done.complete(Unit)
                            }
                        }
                    }
                }
                launch {
                    client.connectionState.first { it == WebSocketClient.ConnectionState.CONNECTED }
                    client.send(req)
                }
                client.connect()
                done.await()
                collector.cancel()
                synchronized(found) { found.toList() }
            }
        } finally {
            client.disconnect()
        }
    }

    /** NIP-42: sign the challenge as the owner and send it, noting its id in [authId] first so its OK is recognised. */
    private suspend fun authenticate(
        client: WebSocketClient,
        url: String,
        challenge: String,
        authId: java.util.concurrent.atomic.AtomicReference<String?>,
    ) {
        val auth = nostrService.signEventAsync(
            kind = 22242,
            content = "",
            tags = listOf(listOf("relay", configStore.config.value.vaultAuthRelayTag(url)), listOf("challenge", challenge)),
            forceOwner = true,
        ) ?: return
        authId.set(auth.id)
        client.send("[\"AUTH\",${serializeEvent(auth)}]")
    }

    private fun flushPendingQueue() {
        val ids = synchronized(pendingSyncQueue) { pendingSyncQueue.toList() }
        for (id in ids) {
            val draft = _drafts.value.find { it.id == id }
            if (draft != null) {
                trySyncDraft(draft)
            } else {
                pendingSyncQueue.remove(id)
            }
        }
    }

    /**
     * Serialize a NostrEvent to JSON string for WebSocket transmission.
     */
    private fun serializeEvent(event: NostrEvent): String = EventPublisher.serializeSignedEvent(event)
}

/**
 * NIP-44 to the account's own key for drafts: local key, Amber, or the
 * account's bunker (as NwcBackupService and PrivateCopyService). Null when it
 * can't (no key, the signer said no). Decrypting never opens Amber: a fetch
 * runs in the background, so a draft it can't open silently waits.
 */
@Singleton
class DraftSelfCipher @Inject constructor(
    private val configStore: ConfigStore,
    private val nostrService: NostrService,
    private val amberSignerService: AmberSignerService,
) {
    /** [silentOnly]: Amber encrypts only if it can without asking (a background re-save). */
    suspend fun encrypt(plaintext: String, me: String, silentOnly: Boolean = false): String? = guard {
        when (configStore.config.value.activeSigningMode()) {
            "amber" -> amberSignerService.nip44Encrypt(plaintext, me, silentOnly)
            "nip46" -> if (bunkerReady(me)) NIP46Service.nip44Encrypt(me, plaintext) else null
            else -> nostrService.resolveSecretKey(forceOwner = false)?.let { sk ->
                withContext(Dispatchers.Default) { HavenBridge.encryptNIP44(plaintext, me, sk) }
            }
        }
    }

    suspend fun decrypt(ciphertext: String, me: String): String? = guard {
        when (configStore.config.value.activeSigningMode()) {
            "amber" -> amberSignerService.nip44Decrypt(ciphertext, me, silentOnly = true)
            "nip46" -> if (bunkerReady(me)) NIP46Service.nip44Decrypt(me, ciphertext) else null
            else -> nostrService.resolveSecretKey(forceOwner = false)?.let { sk ->
                withContext(Dispatchers.Default) { HavenBridge.decryptNIP44(ciphertext, me, sk) }
            }
        }
    }

    private suspend fun guard(op: suspend () -> String?): String? = try {
        op()
    } catch (e: CancellationException) {
        throw e
    } catch (_: Exception) {
        null
    }

    /** The active account's bunker is connected, connecting it if needed (as DMs do). */
    private suspend fun bunkerReady(me: String): Boolean {
        if (NIP46Service.isConnected.value && NIP46Service.connectedPubkey == me) return true
        val config = configStore.config.value
        val bunker = config.bunkerConfig(config.activeOrOwnerNpub()) ?: return false
        return NIP46Service.connectForAccount(bunker, me) != null
    }
}
