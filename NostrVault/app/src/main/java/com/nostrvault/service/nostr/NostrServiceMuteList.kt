package com.nostrvault.service

import android.util.Log
import com.nostrvault.data.model.MuteList
import com.nostrvault.data.model.UnpublishedBlocks
import com.nostrvault.relay.HavenBridge
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import com.nostrvault.service.NostrService.Companion.PROFILE_RELAYS
import com.nostrvault.service.NostrService.Companion.TAG

    // ══════════════════════════════════════════════════════════════════
    // Mute list (kind 10000)
    // ══════════════════════════════════════════════════════════════════

    /**
     * Loads the active account's mute list at launch and on each switch.
     * Nothing asked for it before: it was only applied if it happened to
     * arrive with other events, so after a login people blocked in another
     * client still showed.
     */
    internal fun NostrService.observeMuteList() {
        scope.launch {
            configStore.activeAccountHexPubkey
                .filter { it.isNotEmpty() }
                .distinctUntilChanged()
                .collectLatest { hex ->
                    // Stamped before the lookup: the lifecycle observer below
                    // replays ON_START at once on a cold launch, and an empty
                    // stamp would let that return run a second lookup now.
                    muteListAskedAt[hex] = System.currentTimeMillis()
                    try {
                        syncMuteList(hex)
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        Log.w(TAG, "Mute list sync failed: ${e.message}")
                    }
                    settledMuteLists.update { it + hex }
                }
        }
        // A word muted on another device reached this one only at the next
        // launch: ask again on each return to the app, at most every few
        // minutes (RESEARCH muted words check 2026-12-07 §3 D).
        scope.launch {
            muteListReturns.collect {
                val hex = configStore.activeAccountHexPubkey.value
                if (hex.isEmpty() || !MuteListRefresh.due(muteListAskedAt[hex], System.currentTimeMillis())) return@collect
                muteListAskedAt[hex] = System.currentTimeMillis()
                try {
                    syncMuteList(hex, skipIfOpened = true)
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    Log.w(TAG, "Mute list refresh failed: ${e.message}")
                }
            }
        }
        // The process lifecycle only takes observers on the main thread.
        runCatching {
            android.os.Handler(android.os.Looper.getMainLooper()).post {
                androidx.lifecycle.ProcessLifecycleOwner.get().lifecycle.addObserver(object : androidx.lifecycle.DefaultLifecycleObserver {
                    override fun onStart(owner: androidx.lifecycle.LifecycleOwner) { muteListReturns.tryEmit(Unit) }
                })
            }
        }
    }

    /** Returns to the app; the first start is the launch sync above, so the gate skips it. */
    private val muteListReturns = MutableSharedFlow<Unit>(extraBufferCapacity = 1, onBufferOverflow = kotlinx.coroutines.channels.BufferOverflow.DROP_OLDEST)

    /**
     * Each account's (hex) last applied mute list id whose private part was
     * opened (or had none). A return that finds the same list skips it, so a
     * bunker that asks for approval is not asked again for nothing.
     */
    private val openedMuteListIds = java.util.concurrent.ConcurrentHashMap<String, String>()

    /** When each account's (hex) mute list was last asked for. */
    private val muteListAskedAt = java.util.concurrent.ConcurrentHashMap<String, Long>()

    /** How often a return to the app asks for the mute list again. Pure, so the rule is pinned by tests. */
    internal object MuteListRefresh {
        const val MIN_INTERVAL_MS = 3 * 60_000L

        /** Due when never asked ([lastAt] null) or asked at least [MIN_INTERVAL_MS] ago. */
        fun due(lastAt: Long?, now: Long, minIntervalMs: Long = MIN_INTERVAL_MS): Boolean =
            lastAt == null || now - lastAt >= minIntervalMs
    }

    /** The newest kind 10000 for [hex] from its own relays, the read relays and the profile relays. */
    internal suspend fun NostrService.syncMuteList(hex: String, skipIfOpened: Boolean = false) {
        val config = configStore.config.value
        val ask = (relayLists.value[hex].orEmpty() + config.readRelays + PROFILE_RELAYS).distinct()
        val event = lookupNewestReplaceable(10000, hex, ask).event ?: return
        // A relay has these blocks, though its answer never came: from here another app's unblock counts. Only for a
        // list read from relays; applyMuteList also gets our own unsent one.
        if (replaceableNewest.mayReplace("10000:$hex", event.createdAt, event.id)) stopWaitingFor(hex, event.tags)
        // Launch and switch always apply; a return skips a list already opened.
        if (skipIfOpened && openedMuteListIds[hex] == event.id) return
        applyMuteList(hex, event.id, event.tags, event.content, event.createdAt)
    }

    /** Takes everyone in [tags]' public blocks off [hex]'s waiting list ([UnpublishedBlocks]). */
    private fun NostrService.stopWaitingFor(hex: String, tags: List<List<String>>) {
        val npub = hexToNpub(hex) ?: return
        val listed = MuteList.publicEntries(tags).public.mapNotNull { hexToNpub(it) }.toSet()
        if (configStore.config.value.unpublishedBlocksPerAccount[npub].orEmpty().none { it in listed }) return
        configStore.update { it.copy(unpublishedBlocksPerAccount = UnpublishedBlocks.without(it, npub, listed)) }
    }

    /**
     * Applies [hex]'s mute list, if it is not older than the one applied: the
     * public "p" entries, and the private ones when this device can open the
     * encrypted content. When it can't (a read-only account, a signer that
     * isn't connected), the private entries already known are kept.
     */
    internal suspend fun NostrService.applyMuteList(hex: String, id: String, tags: List<List<String>>, content: String, createdAt: Long) {
        val key = "10000:$hex"
        // NIP-01 via the ledger: newest created_at wins, a same-second tie goes to the lowest id.
        if (!replaceableNewest.record(key, createdAt, id)) return
        heldMuteLists.merge(hex, NostrEvent("", hex, createdAt, 10000, tags, content, "")) { a, b ->
            if (b.createdAt >= a.createdAt) b else a
        }
        val npub = hexToNpub(hex) ?: return

        // The public part goes in at once: opening the private part can wait
        // on a signer for a long time, and muted words in the public tags
        // should not wait with it (§3 E). The private entries already known
        // are kept until it opens.
        // Both writes check, inside the config update, that no newer list has
        // been recorded since: a newer list's write must not be undone by
        // this one landing after it.
        val stillNewest = { replaceableNewest.mayReplace(key, createdAt, id) }
        if (content.isNotBlank()) {
            storeMuteEntries(npub, MuteList.publicEntries(tags), stillNewest)
        }
        val entries = MuteList.entries(tags, content) { ciphertext, nip04 -> decryptOwnList(hex, ciphertext, nip04) }
        if (!stillNewest()) return
        storeMuteEntries(npub, entries, stillNewest)
        if (content.isBlank() || entries.private != null) openedMuteListIds[hex] = id
    }

    /** [entries] into [npub]'s config; a null private part keeps the private entries already known. */
    private fun NostrService.storeMuteEntries(npub: String, entries: MuteList.Entries, stillNewest: () -> Boolean) {
        val published = entries.public.mapNotNull { hexToNpub(it) }
        val private = entries.private?.mapNotNull { hexToNpub(it) }
        configStore.update { config ->
            if (!stillNewest()) return@update config
            val isOwner = npub == config.ownerNpub
            // A block that never went out isn't on this list; it stays blocked.
            val public = UnpublishedBlocks.keptOver(
                config, npub, published, private ?: config.privateBlockedNpubsPerAccount[npub].orEmpty())
            config.copy(
                blockedNpubs = if (isOwner) public else config.blockedNpubs,
                blockedNpubsPerAccount = config.blockedNpubsPerAccount + (npub to public),
                privateBlockedNpubsPerAccount = if (private == null) config.privateBlockedNpubsPerAccount
                    else config.privateBlockedNpubsPerAccount + (npub to private),
                mutedPerAccount = config.mutedPerAccount + (npub to entries.publicMuted),
                privateMutedPerAccount = entries.privateMuted?.let { config.privateMutedPerAccount + (npub to it) }
                    ?: config.privateMutedPerAccount,
            )
        }
    }

    /**
     * [hex]'s own encrypted list content, opened with its key, or null when
     * this device can't. Amber is asked silently only, so a launch never
     * raises its approval screen, unless [mayAsk] (the person just tapped
     * something that needs it); a bunker only when already connected.
     */
    internal suspend fun NostrService.decryptOwnList(hex: String, ciphertext: String, nip04: Boolean, mayAsk: Boolean = false): String? {
        val config = configStore.config.value
        val npub = hexToNpub(hex) ?: return null
        val isActive = hex == activeHexPubkey
        return when (config.effectiveSigningMode(npub)) {
            "amber" -> if (!isActive) null
                else if (nip04) amberSignerService.nip04Decrypt(ciphertext, hex, silentOnly = !mayAsk)
                else amberSignerService.nip44Decrypt(ciphertext, hex, silentOnly = !mayAsk)
            "nip46" -> if (!isActive || !NIP46Service.isConnected.value || NIP46Service.connectedPubkey != hex) null
                else if (nip04) NIP46Service.nip04Decrypt(hex, ciphertext)
                else NIP46Service.nip44Decrypt(hex, ciphertext)
            else -> {
                val forceOwner = when {
                    isActive -> false
                    hex == ownerHexPubkey -> true
                    else -> return null
                }
                val sk = resolveSecretKey(forceOwner) ?: return null
                withContext(Dispatchers.Default) {
                    if (nip04) HavenBridge.decryptNIP04(ciphertext, hex, sk) else HavenBridge.decryptNIP44(ciphertext, hex, sk)
                }
            }
        }
    }

    /**
     * [plaintext] encrypted to [hex] itself with its key, the way
     * [decryptOwnList] opens it, or null when this device can't.
     */
    internal suspend fun NostrService.encryptOwnList(hex: String, plaintext: String, nip04: Boolean): String? {
        val config = configStore.config.value
        val npub = hexToNpub(hex) ?: return null
        val isActive = hex == activeHexPubkey
        return when (config.effectiveSigningMode(npub)) {
            "amber" -> if (!isActive) null
                else if (nip04) amberSignerService.nip04Encrypt(plaintext, hex)
                else amberSignerService.nip44Encrypt(plaintext, hex)
            "nip46" -> if (!isActive || !NIP46Service.isConnected.value || NIP46Service.connectedPubkey != hex) null
                else if (nip04) NIP46Service.nip04Encrypt(hex, plaintext)
                else NIP46Service.nip44Encrypt(hex, plaintext)
            else -> {
                val forceOwner = when {
                    isActive -> false
                    hex == ownerHexPubkey -> true
                    else -> return null
                }
                val sk = resolveSecretKey(forceOwner) ?: return null
                withContext(Dispatchers.Default) {
                    if (nip04) HavenBridge.encryptNIP04(plaintext, hex, sk) else HavenBridge.encryptNIP44(plaintext, hex, sk)
                }
            }
        }
    }

    /**
     * The newest kind 10000 applied per account hex pubkey (tags, content and
     * time only), what a block builds on when the relays return an older one.
     */
    private val heldMuteLists = java.util.concurrent.ConcurrentHashMap<String, NostrEvent>()

    /** Accounts (hex) whose relays were asked for their mute list this launch, found or not, and it applied. */
    private val settledMuteLists = MutableStateFlow<Set<String>>(emptySet())

    /**
     * [settledMuteLists] for screens that keep something from the list's people
     * (My Web's newcomers): they wait for it, so nobody muted is offered before
     * the list lands.
     */
    internal val NostrService.muteListsSettled: StateFlow<Set<String>> get() = settledMuteLists

    internal fun heldMuteList(hex: String): NostrEvent? = heldMuteLists[hex]
