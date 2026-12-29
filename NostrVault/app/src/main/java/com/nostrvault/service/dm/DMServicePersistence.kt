package com.nostrvault.service

import android.util.Log
import com.nostrvault.BuildConfig
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.serialization.json.*
import java.io.File
import com.nostrvault.service.DMService.Companion.CACHE_SAVE_DEBOUNCE_MS
import com.nostrvault.service.DMService.Companion.CACHE_SAVE_MAX_WAIT_MS
import com.nostrvault.service.DMService.Companion.TAG

    // ══════════════════════════════════════════════════════════════════
    // Persistence
    // ══════════════════════════════════════════════════════════════════

    /**
     * Loads the active account's saved inbox, then its signer queue, then lets
     * the relay reads start ([DMService.readMarks]): the marks say what those
     * two files already hold.
     */
    internal fun DMService.loadCachedConversations(generation: Int) {
        val key = currentCacheKey()
        loadedCacheKey = key
        cacheLoading = true
        restoringPending = true
        val ready = CompletableDeferred<DMReadMarks>()
        readMarks = ready
        val oldSave = switchSaveJob
        scope.launch(Dispatchers.IO) {
            // Back to an account whose save is still being written.
            oldSave?.join()
            // Added back after it was removed: only what comes from now on is kept.
            forgetting?.join()
            if (key != null) DMAccountFiles.allowWriting(key, configStore.config.value)
            val dir = configStore.config.value.appSupportDir
            val marks = DMReadMarks(if (key != null && dir != null) File(dir, DMReadMarks.fileName(key)) else null)
            if (switchGeneration == generation) quietBefore = marks.quietBefore
            try {
                if (!loadInbox(key, generation)) marks.forget()
                ifInboxOf(generation) {
                    quietBefore = marks.quietBefore
                    cacheLoading = false
                }
                if (switchGeneration == generation) restorePendingDecrypts(key, generation, marks)
            } finally {
                ifInboxOf(generation) {
                    quietBefore = marks.quietBefore
                    cacheLoading = false
                    restoringPending = false
                }
                ready.complete(marks)
            }
            sweepRemovedAccounts()
        }
    }

    /** Runs [change] only while [generation]'s inbox is the loaded one; a switch waits for it. */
    internal inline fun DMService.ifInboxOf(generation: Int, change: () -> Unit) =
        synchronized(switchLock) { if (switchGeneration == generation) change() }

    /**
     * Whether what was read for [generation] still belongs to the inbox on screen. The active
     * account changes a moment before the inbox follows; its key must not count for the old one.
     */
    internal fun DMService.isInboxOf(generation: Int): Boolean =
        switchGeneration == generation && loadedCacheKey.let { it == null || it == nostrService.activeHexPubkey }

    /** False when there was no whole saved inbox to load, so the relays have to be read again. */
    private suspend fun DMService.loadInbox(key: String?, generation: Int): Boolean {
            try {
                deleteOldKeyCaches()
                val reactionsRead = reactions.load(key?.let { k -> configStore.config.value.appSupportDir?.let { File(it, DMReactionStore.fileName(k)) } }) { switchGeneration == generation }
                if (key == null) return true // no account: nothing to load
                val dir = configStore.config.value.appSupportDir ?: run { if (BuildConfig.DEBUG) Log.w(TAG, "DBG: loadCache appSupportDir NULL"); return true }
                val file = File(dir, "dm_cache_$key.json")
                if (!file.exists()) { if (BuildConfig.DEBUG) Log.w(TAG, "DBG: loadCache no file key=$key"); return false }

                // A send cut off before any relay answered loads as "Not sent" (DMDelivery).
                val rawConvos = DMFiles.read(file, onUnreadable = {}) { json.decodeFromString<List<DMConversation>>(it) }
                    ?.withInterruptedSendsFailed() ?: return false

                // One-time repair: earlier builds decrypted inbound NIP-17 gift
                // wraps with a SINGLE nip44 decrypt and stored the still-encrypted
                // seal content (NIP-44 v2 ciphertext) as the message body. Drop
                // those corrupted entries and DO NOT seed their ids, so the live/
                // catch-up subscriptions re-deliver them and the two-layer unwrap
                // decrypts them correctly. NIP-04 messages were never affected.
                var repaired = 0
                val whole = rawConvos.mapNotNull { conv ->
                    val good = conv.messages.filterNot { msg ->
                        (!msg.isNIP04 && looksLikeNip44Ciphertext(msg.content)).also { if (it) repaired++ }
                    }
                    if (good.isEmpty()) null else conv.copy(messages = good)
                }
                // Copies older builds saved, one per wrap (DMRepeat). Until the save below replaces the
                // file it still has them all, so a kill or a full disk only means this runs again.
                val convos = whole.map(DMRepeat::withoutSavedCopies)
                val copies = whole.sumOf { it.messages.size } - convos.sumOf { it.messages.size }
                if (copies > 0) Log.i(TAG, "took $copies repeated messages out of the saved chats")

                if (BuildConfig.DEBUG) Log.w(TAG, "DBG: loadCache key=$key convos=${convos.size} msgs=${convos.sumOf { it.messages.size }} repairedDropped=$repaired")

                // Seed dedup set with the messages we KEPT (the dropped ones must be
                // allowed to re-decrypt).
                for (conv in convos) {
                    for (msg in conv.messages) {
                        seenGiftWrapIds.add(msg.id)
                        // Your own copy of a message sent here is this bubble, not a new one.
                        msg.selfWrapId?.let { seenGiftWrapIds.add(it) }
                        seenGiftWrapIds.addAll(msg.otherWraps)
                    }
                }

                publishLoaded(convos, generation)

                // Persist the cleaned cache; the relays are read again in full, so the
                // dropped wraps come back and decrypt with the fixed path.
                if (repaired > 0 || copies > 0) saveCachedConversations()
                return repaired == 0 && reactionsRead
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                Log.w(TAG, "DM cache load failed: ${e.message}")
                return false
            }
    }

    /** Puts the saved inbox on screen, with what arrived while the file was read filed into it. */
    private suspend fun DMService.publishLoaded(saved: List<DMConversation>, generation: Int) {
        while (true) {
            val arrived = _conversations.value
            var merged = saved
            for (conv in arrived) for (message in conv.messages) {
                merged = merged.withMessage(conv.id, message, mayAlert(message), visibleConversation == conv.id)
            }
            val done = withContext(Dispatchers.Main.immediate) {
                when {
                    // A switch while this was reading: the file belongs to the old account.
                    switchGeneration != generation -> true
                    _conversations.value !== arrived -> false
                    else -> {
                        _conversations.value = merged
                        if (arrived.isNotEmpty()) saveCachedConversations()
                        true
                    }
                }
            }
            if (done) return
        }
    }

    /**
     * Debounced cache save. Every message add, markRead and status change asks
     * for one, and each write serializes the WHOLE inbox (146 kB at ~500
     * messages), so they coalesce: one write [CACHE_SAVE_DEBOUNCE_MS] after
     * the last ask, but no later than [CACHE_SAVE_MAX_WAIT_MS] after the first
     * unsaved one, so a long catch-up still lands on disk. A message lost to a
     * kill inside that window comes back from the relays. Cancelling the prior
     * job is safe — the write always serializes the latest snapshot.
     */
    internal fun DMService.saveCachedConversations() {
        val now = System.nanoTime() / 1_000_000
        val firstAsk = unsavedSince.takeIf { it > 0L } ?: now.also { unsavedSince = it }
        val wait = minOf(CACHE_SAVE_DEBOUNCE_MS, (firstAsk + CACHE_SAVE_MAX_WAIT_MS - now).coerceAtLeast(0L))
        saveJob?.cancel()
        saveJob = scope.launch(Dispatchers.IO) {
            delay(wait)
            writeCacheNow()
        }
    }

    /** True when the file holds the inbox as it is now. */
    internal fun DMService.writeCacheNow(): Boolean = synchronized(cacheWriteLock) {
        val generation = switchGeneration
        val key = loadedCacheKey ?: return false
        val snapshot = _conversations.value
        // The file is still being read: writing the few messages that came meanwhile would replace it.
        // Asked last, with the switch: neither can have come between the account and its list.
        if (cacheLoading || switchGeneration != generation) return false
        unsavedSince = 0L
        // Nothing changed since the last write of this inbox (e.g. a status set back).
        if (lastWrittenCache.let { it != null && it.first == key && it.second === snapshot }) return true
        if (!writeCache(key, snapshot)) return false
        lastWrittenCache = key to snapshot
        if (BuildConfig.DEBUG) Log.w(TAG, "DBG: writeCache msgs=${snapshot.sumOf { it.messages.size }}")
        return true
    }

    internal fun DMService.writeCache(key: String, conversations: List<DMConversation>): Boolean {
        try {
            val dir = configStore.config.value.appSupportDir ?: return false
            val dirFile = File(dir)
            if (!dirFile.exists()) dirFile.mkdirs()

            val file = File(dir, "dm_cache_$key.json")
            DMFiles.write(file, json.encodeToString(
                kotlinx.serialization.builtins.ListSerializer(DMConversation.serializer()),
                conversations
            ))
            return true
        } catch (e: Exception) {
            Log.w(TAG, "DM cache save failed: ${e.message}")
            return false
        }
    }

    /**
     * The full hex pubkey of the active account, or null with none (then
     * nothing is cached). The old key was the npub's first 12 characters
     * ("npub1" plus 7), which two accounts could share.
     */
    private fun DMService.currentCacheKey(): String? =
        configStore.activeAccountHexPubkey.value.ifEmpty { null }

    /**
     * Deletes caches written under the old keys (truncated npub or hex,
     * "default"). Some hold another account's DMs (written across a switch),
     * and none is read again; the inbox refetches from the relays, so nothing
     * is lost.
     */
    private fun DMService.deleteOldKeyCaches() {
        val dir = configStore.config.value.appSupportDir ?: return
        File(dir).listFiles { f -> DMCacheFiles.isOldKeyCache(f.name) }?.forEach { it.delete() }
    }
