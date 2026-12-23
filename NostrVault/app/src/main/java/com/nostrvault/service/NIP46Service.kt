package com.nostrvault.service

import android.util.Log
import com.nostrvault.fips.FipsSignerLink
import com.nostrvault.relay.AccountBunkerConfig
import com.nostrvault.relay.HavenBridge
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.util.concurrent.atomic.AtomicInteger

/**
 * Port of NIP46Service / cshared.go NIP-46 bridge -- remote signer protocol.
 * All operations delegate to the Go FFI bridge which manages the bunker
 * client lifecycle, WebSocket subscriptions, and RPC timeouts.
 *
 * The Go core (#168) keeps one live bunker session per signer; one of them is
 * active. Switching back to an account whose session is alive re-activates it
 * with no round trip to the signer instead of logging in again (#229 parity).
 */
object NIP46Service {

    private const val TAG = "NIP46Service"

    /** The bunker calls this service makes, so tests can stand in for the native bridge. */
    interface Bridge {
        fun connect(clientSecretKey: String, bunkerUrl: String): String?
        /** Logs in without making the session active; a live one is a no-op. */
        fun connectBackground(clientSecretKey: String, bunkerUrl: String): String?
        fun activate(signerPubkey: String): String?
        fun drop(signerPubkey: String)
        fun ping(): Int
        /** Signs through [signerPubkey]'s live session; null when there is none. */
        fun signWith(signerPubkey: String, eventJson: String): String?
        /** Signs through the active session; null on failure (see [lastError]). */
        fun sign(eventJson: String): String? = null
        /** The Go side's reason for its last failed NIP-46 call (see [NIP46SignError.fromBridge]). */
        fun lastError(): String? = null
    }

    private object NativeBridge : Bridge {
        // A FIPS signer link logs in over the mesh path, never a relay (FipsSignerLink).
        override fun connect(clientSecretKey: String, bunkerUrl: String): String? =
            SignerWaking.around(bunkerUrl) {
                val link = goLink(bunkerUrl) ?: return@around null
                HavenBridge.nip46Connect(clientSecretKey, link)
            }
        override fun connectBackground(clientSecretKey: String, bunkerUrl: String): String? {
            val link = goLink(bunkerUrl) ?: return null
            return HavenBridge.nip46ConnectBackground(clientSecretKey, link)
        }
        override fun activate(signerPubkey: String) = HavenBridge.nip46Activate(signerPubkey)
        override fun drop(signerPubkey: String) = HavenBridge.nip46Drop(signerPubkey)
        override fun ping() = HavenBridge.nip46Ping()
        override fun signWith(signerPubkey: String, eventJson: String) = HavenBridge.nip46SignEventWith(signerPubkey, eventJson)
        override fun sign(eventJson: String) = HavenBridge.nip46SignEvent(eventJson)
        override fun lastError() = HavenBridge.nip46LastError()
    }

    @Volatile internal var bridge: Bridge = NativeBridge

    /**
     * Guards the connect / ensure decision only, so two callers cannot both
     * log in (the second used to tear down, or cancel, the first). It is never
     * held across a sign request: one hung bunker must not freeze every sign.
     */
    private val connectMutex = Mutex()

    /**
     * Serialises background logins ([connectInBackground]) among themselves
     * only. They stay off [connectMutex]: a sleeping owner signer used to hold
     * it for the whole login (up to 90 s), stalling the active account's
     * connect, and with it its bunker signs, DM decrypts and account switches.
     * The Go core keeps a background login from touching the active session.
     */
    private val backgroundConnectMutex = Mutex()

    /** The user pubkey the active session answers for, when connected. */
    @Volatile var connectedPubkey: String? = null
        private set

    /** The Go-side key ([signerKey]) of the active session, when connected. */
    @Volatile internal var activeSignerKey: String? = null
        private set

    /**
     * Kinds signed because the person did something (iOS `userActionKinds`).
     * 10015 is the hashtag Follow button: a tap, like a kind 3 follow.
     */
    val userActionKinds: Set<Int> = setOf(0, 1, 3, 5, 6, 7, 9, 13, 16, 20, 21, 22, 1111, 1984, 9734, 10015, 30023)

    /** Sign requests sent to the active session and not yet answered. */
    private val outstandingRequests = AtomicInteger(0)

    private val _lastError = MutableStateFlow<String?>(null)
    /** Why the last connect for an account failed (e.g. a signer answering as another key). */
    val lastError: StateFlow<String?> = _lastError.asStateFlow()

    private val _isConnected = MutableStateFlow(false)
    /** Whether a bunker session is currently connected (active account's signer). */
    val isConnected: StateFlow<Boolean> = _isConnected.asStateFlow()

    /**
     * Connect to a NIP-46 bunker.
     * @param clientSecretKey Hex secret key for the NIP-46 client session.
     * @param bunkerUrl Full bunker:// URL with relay, pubkey, and secret.
     * @return The signer's public key hex on success, null on failure.
     */
    suspend fun connect(clientSecretKey: String, bunkerUrl: String): String? =
        withContext(Dispatchers.IO) {
            try {
                val pubkey = SignerWaking.around(bunkerUrl) {
                    goLink(bunkerUrl)?.let { HavenBridge.nip46Connect(clientSecretKey, it) }
                } ?: return@withContext null
                connectedPubkey = pubkey
                activeSignerKey = if (pubkey != null) bunkerHost(bunkerUrl) else null
                _isConnected.value = pubkey != null
                pubkey
            } catch (e: Exception) {
                Log.e(TAG, "NIP-46 connect failed: ${e.message}")
                _isConnected.value = false
                null
            }
        }

    /**
     * Makes [expectedPubkey]'s bunker the active signer, under one lock:
     * re-activates its live session when there is one, else logs in. A
     * signer that answers for any other key is dropped and the account left
     * disconnected with an error; it is never kept as connected.
     * @return [expectedPubkey] on success, null otherwise.
     */
    suspend fun connectForAccount(cfg: AccountBunkerConfig, expectedPubkey: String, pairing: Boolean = false): String? =
        connectMutex.withLock {
            withContext(Dispatchers.IO) {
                // A pairing must reach the signer: its new client key and secret
                // are what gets stored, so a live session is never the answer.
                if (!pairing && _isConnected.value && connectedPubkey == expectedPubkey) return@withContext expectedPubkey
                _isConnected.value = false
                connectedPubkey = null
                activeSignerKey = null
                val signer = signerKey(cfg)

                // A FIPS link whose mesh path moved (engine restarted): the live
                // session points at a dead loopback port, so log in again.
                val meshMoved = FipsSignerLink.parse(cfg.bunkerURI) != null && fipsPathChanged(cfg.bunkerURI)
                val reused = try {
                    if (pairing || signer.isEmpty() || meshMoved) null else bridge.activate(signer)
                } catch (e: Exception) { null }
                if (reused != null) {
                    // No ping first: the session's relay pool redials a dropped
                    // socket on its own, and a signer app asleep on the phone
                    // (Clave) misses a ping — which used to throw away a working
                    // session and log in from scratch (up to 90 s, often a fresh
                    // approval) on every switch. A session that really is dead
                    // is caught by [recheckSession] after a sign goes unanswered.
                    if (reused == expectedPubkey) return@withContext accept(expectedPubkey, signer)
                    bridge.drop(signer)
                }

                val pubkey = try {
                    // A stored link's secret was spent by the pairing that stored
                    // it; only a pairing ([pairing], a link just pasted) sends one.
                    bridge.connect(cfg.clientSecretKey, BunkerSecret.forConnect(cfg.bunkerURI, pairing))
                } catch (e: Exception) {
                    Log.e(TAG, "NIP-46 connect failed: ${e.message}")
                    null
                }
                when {
                    pubkey == null -> {
                        _lastError.value = "Could not reach the bunker"
                        null
                    }
                    pubkey != expectedPubkey -> {
                        if (signer.isNotEmpty()) bridge.drop(signer)
                        _lastError.value = "This bunker signs as ${pubkey.take(8)}…, not this account"
                        Log.e(TAG, "NIP-46 connect rejected: signer answered as ${pubkey.take(8)}, expected ${expectedPubkey.take(8)}")
                        null
                    }
                    else -> accept(pubkey, signer)
                }
            }
        }

    /**
     * Opens [cfg]'s bunker session in the background: the owner's bunker while
     * another account is active, so the owner's relay AUTH ([signEventWith])
     * has a session to sign through after a restart. The session never
     * becomes the active signer and [isConnected] / [connectedPubkey] /
     * [lastError] are untouched; a live session is a no-op. A signer
     * answering for any key but [expectedPubkey] is dropped, unless that is
     * the active account's own session: when the owner and the active account
     * share one bunker host, the live session answers as the active account
     * and must stay. True when the session is live for [expectedPubkey].
     */
    suspend fun connectInBackground(cfg: AccountBunkerConfig, expectedPubkey: String, pairing: Boolean = false): Boolean =
        backgroundConnectMutex.withLock {
            withContext(Dispatchers.IO) {
                val signer = signerKey(cfg)
                // Go answers a background login from a live session without
                // sending anything, so a pairing drops that session first: the
                // signer must see the new client key and secret being stored.
                // The active signer's session is never dropped from here.
                if (pairing && signer.isNotEmpty() && signer != activeSignerKey) bridge.drop(signer)
                val pubkey = try {
                    bridge.connectBackground(cfg.clientSecretKey, BunkerSecret.forConnect(cfg.bunkerURI, pairing))
                } catch (e: Exception) {
                    Log.e(TAG, "NIP-46 background connect failed: ${e.message}")
                    null
                }
                when {
                    pubkey == null -> false
                    pubkey != expectedPubkey -> {
                        if (signer.isNotEmpty() && signer != activeSignerKey) bridge.drop(signer)
                        Log.e(TAG, "NIP-46 background connect rejected: signer answered as ${pubkey.take(8)}, expected ${expectedPubkey.take(8)}")
                        false
                    }
                    else -> true
                }
            }
        }

    /**
     * [signEventWith], opening the session first when it is not there: every
     * owner-forced sign while another account is active (relay AUTH for
     * /chat, /private and counts, Blossom auth, the 10050 / 10006 / 10063
     * lists) goes through here, so after a restart the first of them logs the
     * owner's bunker in instead of failing "not connected". [warm] is
     * [SignerRouting.ownerBunkerToWarm]'s answer; null means nothing to open.
     * One login and one retry, so a refusing signer cannot loop.
     */
    suspend fun signEventWithWarmUp(
        signerPubkey: String,
        eventJson: String,
        warm: AccountBunkerConfig?,
        expectedPubkey: String,
    ): String? {
        signEventWith(signerPubkey, eventJson)?.let { return it }
        if (warm == null || !connectInBackground(warm, expectedPubkey)) return null
        return signEventWith(signerPubkey, eventJson)
    }

    /** Resets state between unit tests (no native call). */
    internal fun disconnectForTest() {
        _isConnected.value = false
        connectedPubkey = null
        activeSignerKey = null
        outstandingRequests.set(0)
        _lastError.value = null
        bridge = NativeBridge
    }

    private fun accept(pubkey: String, signer: String): String {
        connectedPubkey = pubkey
        activeSignerKey = signer.ifEmpty { null }
        _isConnected.value = true
        _lastError.value = null
        return pubkey
    }

    /**
     * [FipsSignerLink.goLink] for Go, or null (with [lastError] set) when a
     * FIPS signer is out of reach. A relay link comes back unchanged.
     */
    internal fun goLink(bunkerUrl: String): String? = try {
        FipsSignerLink.goLink(bunkerUrl).link
    } catch (e: FipsSignerLink.Failure) {
        Log.e(TAG, "NIP-46 FIPS: ${e.message}")
        _lastError.value = e.message
        null
    }

    /** Resolves the FIPS path now; true when it differs from the one Go has. */
    private fun fipsPathChanged(bunkerUrl: String): Boolean = try {
        FipsSignerLink.goLink(bunkerUrl).pathChanged
    } catch (e: FipsSignerLink.Failure) {
        true
    }

    /**
     * The signer a bunker link names, read from its text: java.net.URI refuses the whole link over a raw space, `|`
     * or stray `%` in it, which Go takes.
     */
    private fun bunkerHost(uri: String): String =
        uri.substringAfter("://", "").takeWhile { it !in "/?#" }.substringAfterLast('@').substringBefore(':')

    /**
     * The key the Go core files a signer's session under: the bunker link's
     * host (the remote signer's key), else the stored signer key. The stored
     * `signerPubkey` is the account's own key, which differs from the remote
     * signer's for bunkers such as Clave, so it is only a fallback.
     */
    fun signerKey(cfg: AccountBunkerConfig): String =
        bunkerHost(cfg.bunkerURI).ifEmpty { cfg.signerPubkey }

    /**
     * The session to close when an account's bunker config goes from [old] to
     * [new] (null: removed). Pairing again over the same signer already
     * replaced its session in the Go core, so that one is left alone; a
     * different signer's old session would otherwise linger, live, unused.
     */
    fun sessionToClose(old: AccountBunkerConfig?, new: AccountBunkerConfig?): String? {
        val oldKey = old?.let { signerKey(it) }?.ifEmpty { null } ?: return null
        return if (new == null || signerKey(new) != oldKey) oldKey else null
    }

    /**
     * Closes one signer's Go session, e.g. when its account is removed or
     * paired again with another signer.
     */
    fun dropSession(signerKey: String) {
        if (signerKey.isEmpty()) return
        try {
            bridge.drop(signerKey)
        } catch (e: Exception) {
            Log.e(TAG, "NIP-46 drop failed: ${e.message}")
        }
        FipsSignerLink.release(signerKey)
        if (activeSignerKey == signerKey) detachForAccountSwitch()
    }

    /**
     * Stops treating the current session as this app's signer, leaving it
     * connected in the Go core. Used on account switch, so switching back is
     * instant instead of a fresh login.
     */
    fun detachForAccountSwitch() {
        _isConnected.value = false
        connectedPubkey = null
        activeSignerKey = null
    }

    /**
     * A post the signer never answered may mean a broken session: a relay can
     * close the reply subscription for good, or the reply listener can sit in
     * a long redial backoff after an outage. It may also just mean nobody
     * approved it in time. One ping tells them apart; only if that fails too
     * (and [sessionKey] is still the active session, with nothing else in
     * flight) is the session dropped, so the next request logs in afresh.
     */
    internal suspend fun recheckSession(sessionKey: String?) {
        if (sessionKey.isNullOrEmpty() || !stillOnSession(sessionKey)) return
        val alive = withContext(Dispatchers.IO) {
            try { bridge.ping() == 0 } catch (e: Exception) { false }
        }
        if (alive) return
        connectMutex.withLock {
            // Re-check: a switch or another request may have moved on meanwhile.
            if (!stillOnSession(sessionKey)) return
            try { bridge.drop(sessionKey) } catch (e: Exception) { Log.e(TAG, "NIP-46 drop failed: ${e.message}") }
            detachForAccountSwitch()
            _lastError.value = "The signer did not answer"
            Log.e(TAG, "NIP-46: signer did not answer a request or a ping; dropped the session, next request logs in again")
        }
    }

    private fun stillOnSession(sessionKey: String) =
        _isConnected.value && outstandingRequests.get() == 0 && activeSignerKey == sessionKey

    /**
     * Signs through [signerPubkey]'s live session without making it active and
     * without logging in (the owner's relay AUTH while another account is
     * active). Null when there is no live session for it.
     */
    suspend fun signEventWith(signerPubkey: String, eventJson: String): String? =
        withContext(Dispatchers.IO) {
            try {
                bridge.signWith(signerPubkey, eventJson)
            } catch (e: Exception) {
                Log.e(TAG, "NIP-46 signWith failed: ${e.message}")
                null
            }
        }

    /** Disconnect from the NIP-46 bunker. */
    fun disconnect() {
        val signer = activeSignerKey
        try {
            HavenBridge.nip46Disconnect()
        } catch (e: Exception) {
            Log.e(TAG, "NIP-46 disconnect failed: ${e.message}")
        } finally {
            // A FIPS signer's engine started for it alone stops with it (Tron's audit N7).
            signer?.let(FipsSignerLink::release)
            _isConnected.value = false
            connectedPubkey = null
            activeSignerKey = null
        }
    }

    /**
     * Sign an event via the remote signer.
     * @param userInitiated Something the person did (a post, a reaction). Only
     *   then does a failure trigger [recheckSession]: background requests such
     *   as relay AUTH routinely go unanswered and say nothing about the session.
     * @return Signed event JSON string, or null on failure.
     */
    suspend fun signEvent(eventJson: String, userInitiated: Boolean = false): String? {
        // Something the person did: a deadline per try, asked again while unanswered (NIP46PersonSign).
        if (userInitiated) {
            return try {
                signForPerson(eventJson)
            } catch (e: NIP46SignError) {
                Log.w(TAG, "NIP-46 sign for a person's action failed: ${e.message}")
                null
            } catch (e: com.nostrvault.data.model.PostingAccount.AccountChangedException) {
                Log.w(TAG, "NIP-46 sign for a person's action dropped: the account changed")
                null
            }
        }
        // Background work (relay AUTH, lists): one try, no pill, says nothing about the session.
        return withContext(Dispatchers.IO) {
            outstandingRequests.incrementAndGet()
            try {
                HavenBridge.nip46SignEvent(eventJson)
            } catch (e: Exception) {
                Log.e(TAG, "NIP-46 sign failed: ${e.message}")
                null
            } finally {
                outstandingRequests.decrementAndGet()
            }
        }
    }

    /**
     * One request to [sessionKey]'s session (the active one when it has no
     * key) for something the person did: the signed JSON, or a
     * [NIP46SignError] saying why not. Named, not "whichever is active", so an
     * account switch right before it can't put it in front of another signer.
     * No answer, or no live session, may mean a broken one: [recheckSession].
     */
    internal suspend fun signActiveOnce(eventJson: String, sessionKey: String?): String {
        val signed = withContext(Dispatchers.IO) {
            outstandingRequests.incrementAndGet()
            try {
                (if (sessionKey.isNullOrEmpty()) bridge.sign(eventJson) else bridge.signWith(sessionKey, eventJson))
                    ?.let { Result.success(it) }
                    ?: Result.failure(NIP46SignError.fromBridge(runCatching { bridge.lastError() }.getOrNull()))
            } catch (e: Exception) {
                Log.e(TAG, "NIP-46 sign failed: ${e.message}")
                Result.failure(NIP46SignError.SignerFailed(e.message ?: "bridge call failed"))
            } finally {
                outstandingRequests.decrementAndGet()
            }
        }
        signed.exceptionOrNull()?.let { if (NIP46SignError.meansNoAnswer(it)) recheckSession(sessionKey) }
        return signed.getOrThrow()
    }

    /** Get the signer's public key. */
    suspend fun getPublicKey(): String? =
        withContext(Dispatchers.IO) {
            try {
                HavenBridge.nip46GetPublicKey()
            } catch (e: Exception) {
                Log.e(TAG, "NIP-46 getPublicKey failed: ${e.message}")
                null
            }
        }

    /** Encrypt via NIP-44 through the remote signer. */
    suspend fun nip44Encrypt(targetPubkey: String, plaintext: String): String? =
        withContext(Dispatchers.IO) {
            try {
                HavenBridge.nip46NIP44Encrypt(targetPubkey, plaintext)
            } catch (e: Exception) {
                Log.e(TAG, "NIP-46 NIP44 encrypt failed: ${e.message}")
                null
            }
        }

    /** Decrypt via NIP-44 through the remote signer. */
    suspend fun nip44Decrypt(targetPubkey: String, ciphertext: String): String? =
        withContext(Dispatchers.IO) {
            try {
                HavenBridge.nip46NIP44Decrypt(targetPubkey, ciphertext)
            } catch (e: Exception) {
                Log.e(TAG, "NIP-46 NIP44 decrypt failed: ${e.message}")
                null
            }
        }

    /** Encrypt via NIP-04 through the remote signer. */
    suspend fun nip04Encrypt(targetPubkey: String, plaintext: String): String? =
        withContext(Dispatchers.IO) {
            try {
                HavenBridge.nip46NIP04Encrypt(targetPubkey, plaintext)
            } catch (e: Exception) {
                Log.e(TAG, "NIP-46 NIP04 encrypt failed: ${e.message}")
                null
            }
        }

    /** Decrypt via NIP-04 through the remote signer. */
    suspend fun nip04Decrypt(targetPubkey: String, ciphertext: String): String? =
        withContext(Dispatchers.IO) {
            try {
                HavenBridge.nip46NIP04Decrypt(targetPubkey, ciphertext)
            } catch (e: Exception) {
                Log.e(TAG, "NIP-46 NIP04 decrypt failed: ${e.message}")
                null
            }
        }

    /** Ping the remote signer. Returns true on success. */
    suspend fun ping(): Boolean =
        withContext(Dispatchers.IO) {
            try {
                HavenBridge.nip46Ping() == 0
            } catch (e: Exception) {
                Log.e(TAG, "NIP-46 ping failed: ${e.message}")
                false
            }
        }

    // ── Sign in with a signer app (nostrconnect://) ──────────────────────

    /**
     * One pairing attempt in the client-initiated flow: we show a
     * nostrconnect:// URI carrying our pubkey and a fresh secret, and the
     * signer app answers with that secret. Kept for the whole attempt so
     * "Open signer again" re-sends the SAME request (iOS `NostrConnectRequest`).
     */
    data class NostrConnectRequest(
        val uri: String,
        val clientSecretKey: String,
        val clientPubkey: String,
        val secret: String,
        val relays: List<String>,
        /** Unix seconds; the answer is read from here on (a little before shown). */
        val startedAt: Long,
    )

    /**
     * relay.powr.build is the relay Clave's push proxy watches and it keeps
     * kind 24133, so an answer sent while this app was in the background can
     * be read back. relay.btcforplebs.com took a stranger's 24133 and passes
     * it on live but doesn't keep it (checked 2026-11-29); it replaced damus
     * (Logen 2026-11-29: damus out, never nos.lol). Same pair as iOS (A-O7).
     */
    val nostrConnectRelays = listOf("wss://relay.powr.build", "wss://relay.btcforplebs.com")

    private const val NOSTR_CONNECT_PERMS = "sign_event,nip04_encrypt,nip04_decrypt,nip44_encrypt,nip44_decrypt"

    /** The nostrconnect:// URI for [clientPubkey] and [secret] (NIP-46 client-initiated). */
    fun nostrConnectUri(clientPubkey: String, secret: String, relays: List<String>): String {
        val params = relays.map { "relay" to it } + listOf(
            "secret" to secret,
            "perms" to NOSTR_CONNECT_PERMS,
            "name" to "Nostr Vault",
            "url" to "https://nostrvault.app",
            "image" to "https://nostrvault.app/assets/haven_icon.png",
        )
        return "nostrconnect://$clientPubkey?" + params.joinToString("&") { (k, v) -> "$k=${queryEncode(v)}" }
    }

    /**
     * The bunker:// form of a finished nostrconnect pairing: how every later
     * reconnect reaches the signer. No secret — the pairing is already made,
     * and the signer answers a paired app's connect with "ack".
     */
    fun bunkerUri(signerPubkey: String, relays: List<String>): String =
        "bunker://$signerPubkey" +
            if (relays.isEmpty()) "" else "?" + relays.joinToString("&") { "relay=${queryEncode(it)}" }

    /** Percent-encodes a query value, keeping `:` and `/` readable as iOS does; space is %20, never `+`. */
    private fun queryEncode(value: String): String =
        java.net.URLEncoder.encode(value, "UTF-8")
            .replace("+", "%20")
            .replace("%3A", ":")
            .replace("%2F", "/")

    /** A fresh pairing request: a new client key and a random 16-byte secret. */
    fun makeNostrConnectRequest(nowSeconds: Long = System.currentTimeMillis() / 1000): NostrConnectRequest? {
        val parts = HavenBridge.generateKeyPair()?.split(":")
        if (parts == null || parts.size != 2) return null
        val (clientSK, clientPK) = parts
        val bytes = ByteArray(16).also { java.security.SecureRandom().nextBytes(it) }
        val secret = bytes.joinToString("") { "%02x".format(it) }
        return NostrConnectRequest(
            uri = nostrConnectUri(clientPK, secret, nostrConnectRelays),
            clientSecretKey = clientSK,
            clientPubkey = clientPK,
            secret = secret,
            relays = nostrConnectRelays,
            startedAt = nowSeconds - 5,
        )
    }

    /**
     * Waits for the signer's answer to [request] in 15 s rounds, so the
     * caller's coroutine can be cancelled between them. The Go side accepts
     * only a signed kind 24133 to our key whose result is our secret ("ack"
     * is refused: anyone can publish one). Returns the signer's pubkey, or
     * null on timeout.
     */
    suspend fun awaitNostrConnect(request: NostrConnectRequest, timeoutMs: Long = 300_000): String? {
        val deadline = System.currentTimeMillis() + timeoutMs
        val relaysJson = org.json.JSONArray(request.relays).toString()
        while (System.currentTimeMillis() < deadline) {
            kotlinx.coroutines.currentCoroutineContext().ensureActive()
            val pubkey = withContext(Dispatchers.IO) {
                try {
                    HavenBridge.nip46AwaitNostrConnect(
                        request.clientSecretKey, relaysJson, request.secret, request.startedAt, 15,
                    )
                } catch (e: Exception) {
                    Log.e(TAG, "NIP-46 nostrconnect wait failed: ${e.message}")
                    null
                }
            }
            if (!pubkey.isNullOrEmpty()) return pubkey
        }
        return null
    }

    /** Get pending auth URL (consumed on read). */
    fun getPendingAuthUrl(): String? =
        try {
            HavenBridge.nip46GetPendingAuthUrl()
        } catch (e: Exception) {
            null
        }
}
