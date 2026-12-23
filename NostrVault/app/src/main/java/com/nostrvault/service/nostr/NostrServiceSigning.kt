package com.nostrvault.service

import android.util.Log
import com.nostrvault.BuildConfig
import com.nostrvault.relay.HavenBridge
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.sync.withPermit
import kotlinx.serialization.json.*
import com.nostrvault.service.NostrService.Companion.TAG
import com.nostrvault.data.model.PostingAccount

    // ══════════════════════════════════════════════════════════════════
    // Event signing
    // ══════════════════════════════════════════════════════════════════

    /**
     * Sign in the active signing mode (local key, NIP-46 bunker or Amber) and
     * publish, off the caller's thread. Every event goes through signEventAsync:
     * a separate local-only signer let reactions, reposts, lists and deletes skip
     * the bunker — silently doing nothing for bunker-only accounts.
     */
    fun NostrService.signAndPost(
        kind: Int,
        content: String,
        tags: List<List<String>> = emptyList(),
        forceOwner: Boolean = false,
        notBefore: Long = 0,
    ) {
        scope.launch(Dispatchers.IO) {
            val event = try {
                signEventAsync(kind = kind, content = content, tags = tags, forceOwner = forceOwner, notBefore = notBefore)
            } catch (e: Exception) {
                Log.e(TAG, "signAndPost: kind $kind not signed: ${e.message}")
                null
            }
            event?.let { postEvent(it) }
        }
    }

    internal suspend fun NostrService.signEventRouted(
        kind: Int,
        content: String,
        tags: List<List<String>>,
        forceOwner: Boolean,
        silentOnly: Boolean = false,
        notBefore: Long = 0,
        background: Boolean = false,
    ): NostrEvent? = withContext(Dispatchers.IO) {
        val signingMode = configStore.config.value.activeSigningMode()
        if (BuildConfig.DEBUG) Log.d(TAG, "signEventAsync: kind=$kind signingMode=$signingMode bridgeLoaded=${com.nostrvault.relay.HavenBridge.isLoaded}")

        // Owner-forced events while another account is active go to the
        // OWNER's own signer (#168 parity), never the active account's.
        val route = SignerRouting.route(configStore.config.value, forceOwner, ownerHexPubkey, activeHexPubkey)
        when (route) {
            is SignerRoute.Unavailable -> throw IllegalStateException(route.reason)
            is SignerRoute.BunkerSession -> {
                val eventJson = EventPublisher.buildUnsignedEvent(
                    kind = kind, content = content,
                    tags = EventPublisher.appendClientTag(tags, kind), pubkey = ownerHexPubkey,
                    notBefore = notBefore,
                )
                // After a restart with another account active only that
                // account's bunker has a session; the first owner sign opens
                // the owner's in the background and tries once more.
                val signed = gatedIfBackground(kind) {
                    NIP46Service.signEventWithWarmUp(
                        route.signerPubkey, eventJson,
                        warm = SignerRouting.ownerBunkerToWarm(configStore.config.value, ownerHexPubkey, activeHexPubkey),
                        expectedPubkey = ownerHexPubkey,
                    )
                } ?: throw IllegalStateException("The owner's signer is not connected")
                return@withContext requireSignedAsRequested(eventJson, parseSignedEvent(signed), "NIP-46 signer (owner)")
            }
            is SignerRoute.Amber -> if (route.asOwner) {
                val eventJson = EventPublisher.buildUnsignedEvent(
                    kind = kind, content = content,
                    tags = EventPublisher.appendClientTag(tags, kind), pubkey = ownerHexPubkey,
                    notBefore = notBefore,
                )
                val signed = amberSignerService.signEvent(eventJson, asOwner = true, silentOnly = silentOnly)
                    ?: throw IllegalStateException("Amber signer failed")
                return@withContext requireSignedAsRequested(eventJson, parseSignedEvent(signed), "Amber (owner)")
            }
            is SignerRoute.Local -> if (route.asOwner && signingMode != "local") {
                return@withContext signLocally(kind, content, tags, forceOwner = true, notBefore = notBefore)
            }
            SignerRoute.ActiveBunker -> Unit
        }

        when (signingMode) {
            "nip46" -> {
                val account = activeHexPubkey
                val finalTags = EventPublisher.appendClientTag(tags, kind)
                val eventJson = EventPublisher.buildUnsignedEvent(
                    kind = kind,
                    content = content,
                    tags = finalTags,
                    pubkey = if (forceOwner) ownerHexPubkey else account,
                    notBefore = notBefore,
                )
                val signed = if (kind in NIP46Service.userActionKinds && !background) {
                    // Something the person did: the log-in counts toward each try's deadline, an
                    // unanswered try is asked again, and the reason comes back (NIP46PersonSign).
                    val bunker = configStore.config.value.let { it.bunkerConfig(it.activeOrOwnerNpub()) }
                    NIP46Service.signForPerson(
                        eventJson, bunker?.bunkerURI.orEmpty(), bunker?.let(NIP46Service::signerKey).orEmpty(),
                        sameAccount = { activeHexPubkey == account },
                    ) { ensureBunkerConnected() }
                } else {
                    ensureBunkerConnected()
                    gatedIfBackground(kind) { NIP46Service.signEvent(eventJson) }
                        ?: throw IllegalStateException("NIP-46 remote signer failed")
                }
                return@withContext requireSignedAsRequested(eventJson, parseSignedEvent(signed), "NIP-46 signer")
            }
            "amber" -> {
                val finalTags = EventPublisher.appendClientTag(tags, kind)
                val eventJson = EventPublisher.buildUnsignedEvent(
                    kind = kind,
                    content = content,
                    tags = finalTags,
                    pubkey = if (forceOwner) ownerHexPubkey else activeHexPubkey,
                    notBefore = notBefore,
                )
                val signed = amberSignerService.signEvent(eventJson, silentOnly = silentOnly)
                    ?: throw IllegalStateException("Amber signer failed")
                return@withContext requireSignedAsRequested(eventJson, parseSignedEvent(signed), "Amber")
            }
            else -> {
                // Local signing
                signLocally(kind, content, tags, forceOwner, notBefore)
            }
        }
    }

    /**
     * The active account can read but not sign: a browse-only Vault, or local
     * signing with no key stored. Amber and bunkers sign elsewhere, so count as
     * able. Checks the key is there without decrypting it (no NIP-49 scrypt).
     */
    fun NostrService.isReadOnlyAccount(): Boolean {
        val config = configStore.config.value
        return isReadOnlySigning(config.activeSigningMode(), hasLocalKey = hasLocalSigningKey())
    }

    private fun NostrService.hasLocalSigningKey(): Boolean {
        val config = configStore.config.value
        val npub = config.activeAccountNpub
        return if (npub == null) {
            config.ownerHexKey != null || config.ownerNcryptsec != null ||
                (ownerHexPubkey.isNotEmpty() && credentialStore.getNsec(ownerHexPubkey) != null)
        } else {
            credentialStore.getCredentialHexKey(npub) != null ||
                com.nostrvault.relay.HavenBridge.decodeNpub(npub)?.let { credentialStore.getNsec(it) } != null
        }
    }

    /** Signs with the local key of the owner ([forceOwner]) or the active account. */
    internal fun NostrService.signLocally(kind: Int, content: String, tags: List<List<String>>, forceOwner: Boolean, notBefore: Long = 0): NostrEvent {
        if (!com.nostrvault.relay.HavenBridge.isLoaded) {
            throw IllegalStateException("Native library not loaded")
        }
        val secretKey = resolveSecretKey(forceOwner)
            ?: throw IllegalStateException("No signing key available (ownerHexKey=${configStore.config.value.ownerHexKey != null}, ownerNpub=${configStore.config.value.ownerNpub.take(8)})")
        val finalTags = EventPublisher.appendClientTag(tags, kind)
        val pubkey = if (forceOwner) ownerHexPubkey else activeHexPubkey
        val eventJson = EventPublisher.buildUnsignedEvent(
            kind = kind, content = content, tags = finalTags, pubkey = pubkey, notBefore = notBefore,
        )

        // Apply NIP-13 proof of work if enabled for this event kind
        val powDifficulty = powPreferences.difficultyForKind(kind)
        val signed = if (powDifficulty > 0) {
            EventPublisher.mineAndSignWithGoBackend(eventJson, secretKey, powDifficulty)
                ?: EventPublisher.signWithGoBackend(eventJson, secretKey) // fallback
        } else {
            EventPublisher.signWithGoBackend(eventJson, secretKey)
        }
            ?: throw IllegalStateException("Go signEvent failed (pubkey=${pubkey.take(8)}, keyLen=${secretKey.length})")
        return parseSignedEvent(signed)
            ?: throw IllegalStateException("Failed to parse signed event")
    }

    /**
     * Sign with NIP-13 proof of work.
     */
    fun NostrService.mineAndSignEvent(
        kind: Int,
        content: String,
        tags: List<List<String>> = emptyList(),
        difficulty: Int = 0,
        maxAttempts: Int = 10_000_000,
        password: String? = null,
        forceOwner: Boolean = false,
    ): NostrEvent? {
        com.nostrvault.util.SecretKeyLeak.requireEventSafe(kind, content, tags)
        val finalTags = EventPublisher.appendClientTag(tags, kind)
        val secretKey = resolveSecretKey(forceOwner) ?: return null

        val eventJson = EventPublisher.buildUnsignedEvent(
            kind = kind,
            content = content,
            tags = finalTags,
            pubkey = if (forceOwner) ownerHexPubkey else activeHexPubkey,
        )

        val signed = EventPublisher.mineAndSignWithGoBackend(
            eventJson, secretKey, difficulty, maxAttempts
        ) ?: return null
        return parseSignedEvent(signed)
    }

    internal fun NostrService.resolveSecretKey(forceOwner: Boolean): String? {
        val config = configStore.config.value
        return if (forceOwner || config.activeAccountNpub == null) {
            // Owner key — try config hex key first, then NIP-49 decrypt, then credential store fallback
            config.ownerHexKey
                ?: config.ownerNcryptsec?.let { ncryptsec ->
                    val npub = config.ownerNpub.ifEmpty { return@let null }
                    val password = credentialStore.getKeychainPassword(npub) ?: return@let null
                    NIP49Service.decrypt(ncryptsec, password)
                }
                ?: credentialStore.getNsec(ownerHexPubkey.ifEmpty { return null })
        } else {
            // Non-owner account key: stored hex key, or nsec keyed by hex pubkey.
            val npub = config.activeAccountNpub!!
            credentialStore.getCredentialHexKey(npub)
                ?: com.nostrvault.relay.HavenBridge.decodeNpub(npub)?.let { credentialStore.getNsec(it) }
        }
    }

    /**
     * The Go bunker session only exists in this process: after a restart nothing
     * reconnected it until the user switched accounts, so every signature failed.
     * Reconnect with the active account's stored bunker config, and refuse a
     * signer that answers for a different account.
     */
    private suspend fun NostrService.ensureBunkerConnected() {
        val cfg = configStore.config.value
        val bunker = cfg.bunkerConfig(cfg.activeOrOwnerNpub())
            ?: throw IllegalStateException("No bunker configured for this account")
        // The connect/ensure decision runs under NIP46Service's lock and checks
        // the signer's key; a wrong-key signer is dropped, not kept.
        NIP46Service.connectForAccount(bunker, activeHexPubkey)
            ?: throw IllegalStateException(NIP46Service.lastError.value ?: "Could not reach the bunker")
    }

    private suspend fun <T> NostrService.gatedIfBackground(kind: Int, block: suspend () -> T): T =
        if (kind in backgroundSignerKinds) backgroundSignerGate.withPermit { block() } else block()

    /**
     * An external signer's answer is only accepted if it is the event we asked
     * for, under the pubkey we asked for. A valid signature proves nothing about
     * identity: a signer paired to another account signs happily as that account.
     */
    private fun NostrService.requireSignedAsRequested(requestJson: String, signed: NostrEvent?, signer: String): NostrEvent {
        if (signed == null) throw IllegalStateException("$signer returned an unreadable event")
        val req = this.json.parseToJsonElement(requestJson).jsonObject
        val wantPubkey = req["pubkey"]?.jsonPrimitive?.contentOrNull
        val wantTags = req["tags"]?.jsonArray?.map { t -> t.jsonArray.map { it.jsonPrimitive.contentOrNull ?: "" } }
        if (signed.pubkey != wantPubkey) {
            throw IllegalStateException("$signer signed as ${signed.pubkey.take(8)}…, not this account (${wantPubkey?.take(8)}…)")
        }
        if (signed.kind != req["kind"]?.jsonPrimitive?.intOrNull ||
            signed.createdAt != req["created_at"]?.jsonPrimitive?.longOrNull ||
            signed.content != req["content"]?.jsonPrimitive?.contentOrNull ||
            signed.tags != wantTags
        ) {
            throw IllegalStateException("$signer changed the event it was asked to sign")
        }
        return signed
    }

    internal fun NostrService.parseSignedEvent(json: String): NostrEvent? {
        return try {
            val obj = this.json.parseToJsonElement(json).jsonObject
            NostrEvent(
                id = obj["id"]?.jsonPrimitive?.contentOrNull ?: return null,
                pubkey = obj["pubkey"]?.jsonPrimitive?.contentOrNull ?: return null,
                createdAt = obj["created_at"]?.jsonPrimitive?.longOrNull ?: return null,
                kind = obj["kind"]?.jsonPrimitive?.intOrNull ?: return null,
                tags = obj["tags"]?.jsonArray?.map { tagArr ->
                    tagArr.jsonArray.map { it.jsonPrimitive.contentOrNull ?: "" }
                } ?: emptyList(),
                content = obj["content"]?.jsonPrimitive?.contentOrNull ?: "",
                sig = obj["sig"]?.jsonPrimitive?.contentOrNull ?: return null,
            )
        } catch (e: Exception) {
            Log.w(TAG, "Failed to parse signed event: ${e.message}")
            null
        }
    }

/** Pure part of [isReadOnlyAccount]. */
internal fun isReadOnlySigning(signingMode: String, hasLocalKey: Boolean): Boolean =
    signingMode == "browse" || (signingMode == "local" && !hasLocalKey)

    internal suspend fun NostrService.signEventAsyncImpl(
        kind: Int,
        content: String,
        tags: List<List<String>> = emptyList(),
        password: String? = null,
        forceOwner: Boolean = false,
        lockedTo: PostingAccount.Lock? = null,
        silentOnly: Boolean = false,
        notBefore: Long = 0,
        background: Boolean = false,
    ): NostrEvent? {
        // With [lockedTo], refuse to sign unless that account is still the
        // active one, and refuse the result unless it carries its key.
        if (lockedTo != null) requireStillPostingAs(lockedTo, eventPubkey = null)
        // A secret key in a profile, post, reply or article is never signed,
        // so no signer (local, bunker or Amber) ever sees it.
        com.nostrvault.util.SecretKeyLeak.requireEventSafe(kind, content, tags)
        val event = signEventRouted(kind, content, tags, forceOwner, silentOnly, notBefore, background)
        if (lockedTo != null && event != null) requireStillPostingAs(lockedTo, eventPubkey = event.pubkey)
        // A list this app signed is the owner's own edit: no wipe alarm for it.
        if (event != null) com.nostrvault.service.OwnListEdits.record(event.kind, event.id)
        return event
    }

    /**
     * The account active right now, for `signEventAsync(lockedTo:)`. Take it
     * when Post is tapped, before any upload.
     */
    internal fun NostrService.lockPostingAccountImpl(): PostingAccount.Lock {
        val cfg = configStore.config.value
        return PostingAccount.Lock(npub = PostingAccount.resolve(cfg.activeAccountNpub, cfg.ownerNpub), hex = activeHexPubkey)
    }

    /**
     * Throws [PostingAccount.AccountChangedException] unless [lock] is still
     * the active account and, once signed, [eventPubkey] is its key.
     */
    internal fun NostrService.requireStillPostingAsImpl(lock: PostingAccount.Lock, eventPubkey: String?) {
        val cfg = configStore.config.value
        val ok = if (eventPubkey == null) {
            PostingAccount.resolve(cfg.activeAccountNpub, cfg.ownerNpub) == lock.npub
        } else {
            PostingAccount.signedAsLocked(lock, cfg.activeAccountNpub, cfg.ownerNpub, eventPubkey)
        }
        if (!ok) {
            Log.w(TAG, "account changed while posting – locked=${lock.npub.take(20)} signed=${eventPubkey?.take(8)}; not publishing")
            throw PostingAccount.AccountChangedException()
        }
    }
