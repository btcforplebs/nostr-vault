package com.nostrvault.relay

import android.util.Log
import com.nostrvault.data.model.QuoteRef

/**
 * JNI bridge to the Haven Go relay shared library (libhaven.so).
 *
 * NOTE: "Haven" is the Go relay binary name — acceptable per branding rules.
 * All user-facing references use "Nostr Vault".
 *
 * The Go relay runs in-process via c-shared build mode. On iOS/macOS this
 * is done via a subprocess + C archive; on Android we load a .so and call
 * exported C functions through JNI.
 */
object HavenBridge {

    private const val TAG = "HavenBridge"

    /** Tracks whether the native library has been loaded successfully. */
    @Volatile
    var isLoaded: Boolean = false
        private set

    init {
        try {
            // The Go runtime reads these when the library loads.
            GoRuntimeEnv.ensure()
            System.loadLibrary("haven")
            System.loadLibrary("nostrvault-jni")
            isLoaded = true
            Log.i(TAG, "libhaven.so + libnostrvault-jni.so loaded successfully")
        } catch (e: UnsatisfiedLinkError) {
            isLoaded = false
            Log.e(TAG, "Failed to load native libraries: ${e.message}")
        }
    }

    // -----------------------------------------------------------------------
    // Relay lifecycle
    // -----------------------------------------------------------------------

    /**
     * Set an environment variable before starting the relay.
     * Maps to Go: SetHavenEnvC(key, value)
     */
    external fun setEnv(key: String, value: String)

    /**
     * Start the relay. If [importMode] is true, runs a one-shot import
     * instead of the persistent relay server.
     * Maps to Go: StartRelayC(importMode)
     */
    external fun startRelay(importMode: Boolean)

    /**
     * Stop the relay and close all databases.
     * Maps to Go: StopRelayC()
     */
    external fun stopRelay()

    /**
     * Whether the last stopped run is still shutting down: its databases
     * are open and every start is refused until it ends ([RelayDrainState]).
     * Maps to Go: RelayDrainingC()
     */
    external fun relayDraining(): Boolean

    /**
     * Trigger an immediate inbox + owner catch-up pull in the running relay,
     * fetching newly tagged events (replies, reactions, zaps, reposts, mentions,
     * DMs) and the owner's own notes from external relays into the local DBs.
     * Non-blocking and safe to call when the relay is not running.
     * Maps to Go: RequestRelaySyncC()
     */
    external fun requestRelaySync()

    private external fun requestCatchUpNative()

    /**
     * The app came back from absence: an inbox + owner catch-up round, like
     * [requestRelaySync], that may post a "while you were away" summary (RT-5).
     * The engine spaces rounds at least 60 s apart (minSyncGap). Safe before
     * the library loads or with the relay down.
     * Maps to Go: RequestCatchUpC()
     */
    fun requestCatchUp() {
        if (!isLoaded) return
        runCatching { requestCatchUpNative() }
            .onFailure { android.util.Log.w("HavenBridge", "requestCatchUp: $it") }
    }

    private external fun setMeshServingNative(on: Boolean)

    /**
     * Open or close the relay's FIPS mesh port (loopback, blob reads only).
     * It listens only while sharing is on. Kept across relay restarts.
     * Maps to Go: SetMeshServingC()
     */
    fun setMeshServing(on: Boolean) {
        if (!isLoaded) return
        runCatching { setMeshServingNative(on) }
            .onFailure { android.util.Log.w("HavenBridge", "setMeshServing($on): $it") }
    }

    /**
     * This vault's mesh npub (HAVEN_MESH_NPUB). A NIP-42 AUTH through the mesh door must name
     * ws://<npub>.fips, never what the client put in Host (haven-go mesh_door_relays.go); with none,
     * no AUTH over the mesh succeeds. Safe to call before the library loads.
     */
    fun setMeshNpub(npub: String?) {
        if (!isLoaded) return
        runCatching { setEnv("HAVEN_MESH_NPUB", npub.orEmpty()) }
            .onFailure { android.util.Log.w("HavenBridge", "setMeshNpub: $it") }
    }

    /**
     * Re-run the copy from the Mac relay and its missing-events check; the
     * result lands in mac_sync_status.json. Non-blocking, coalesced, and a
     * no-op without a Mac relay or when the relay is not running.
     * Maps to Go: RequestMacSyncCheckC()
     */
    external fun requestMacSyncCheck()

    /**
     * Tell the relay whether the app is on screen. Work that only serves the
     * screen (the Popular tally's engagement firehose) pauses while it isn't.
     * Until this is first called the relay treats the app as on screen.
     * Maps to Go: SetAppForegroundC(on)
     */
    external fun setAppForeground(on: Boolean)

    /**
     * Stores the file at [path] in this vault's Blossom store as the owner's,
     * with no signature: the app's own way in for a vault with no account key
     * (npub only). In-process only, not an HTTP route. The file must hash to
     * [sha256]. True when the blob is there now.
     * Maps to Go: ImportOwnerBlobC(path, sha256, mimeType)
     */
    external fun importOwnerBlob(path: String, sha256: String, mimeType: String): Boolean

    /**
     * A full Go GC that hands free memory back to the system. Sync and import
     * rounds spike the heap, and Go keeps the peak until something else frees
     * it, which on an idle relay can be an hour away. Tens to hundreds of ms:
     * never on the main thread. iOS calls it on background too.
     * Maps to Go: TrimMemoryC()
     */
    external fun trimMemory()

    private external fun reloadRelayListsNative(): Int

    private external fun setRelaySignInKeyNative(sk: String): Int

    /**
     * The owner's key for the engine's own NIP-42 sign-in ("" for none): 0 taken or cleared, 1 not a
     * valid key, -1 this libhaven has no sign-in. Use [RelaySignInKey.push]. Maps to Go: SetRelaySignInKeyC()
     */
    fun setRelaySignInKey(sk: String): Int {
        if (!isLoaded) return -1
        return try {
            setRelaySignInKeyNative(sk)
        } catch (e: UnsatisfiedLinkError) {
            Log.w(TAG, "setRelaySignInKey unavailable: ${e.message}")
            -1
        }
    }

    /**
     * The running relay takes its Write, DM and seed relay lists from their files again, without a
     * restart: 1 reloaded, 0 unchanged, 2 a file couldn't be read, 3 no relay runs, -1 this libhaven
     * has no reload. Anything but 0 or 1 means restart instead. Maps to Go: ReloadRelayListsC()
     */
    fun reloadRelayLists(): Int {
        if (!isLoaded) return -1
        return try {
            reloadRelayListsNative()
        } catch (e: UnsatisfiedLinkError) {
            Log.w(TAG, "reloadRelayLists unavailable: ${e.message}")
            -1
        }
    }

    // -----------------------------------------------------------------------
    // Database operations
    // -----------------------------------------------------------------------

    /**
     * Export all relay databases to a zip file.
     * Returns 0 on success, 1 on failure.
     */
    external fun backupDatabase(outputPath: String): Int

    /**
     * Import relay databases from a zip file.
     * Returns 0 on success, 1 on failure.
     */
    external fun restoreDatabase(inputPath: String): Int

    /**
     * [restoreDatabase] for setup: refuses a backup that holds no valid event
     * signed by the owner, so someone else's backup is never merged into a
     * new vault. Returns 0 on success, 1 on failure, 2 when the backup is not
     * the owner's (RestoreOwnBackupC).
     */
    external fun restoreOwnBackup(inputPath: String): Int

    /** Backup databases to configured cloud provider. */
    external fun backupToCloud(): Int

    /** Restore databases from configured cloud provider. */
    external fun restoreFromCloud(): Int

    /** Zip a directory to a file. */
    external fun zipDirectory(dirPath: String, zipPath: String): Int

    /** Unzip a file to a directory. */
    external fun unzipDirectory(zipPath: String, destPath: String): Int

    // -----------------------------------------------------------------------
    // Cryptographic operations
    // -----------------------------------------------------------------------

    /** Sign a Nostr event JSON with the given secret key hex. Returns signed event JSON. */
    external fun signEvent(eventJson: String, secretKeyHex: String): String?

    private external fun verifyEventNative(eventJson: String): Boolean

    /**
     * True when [eventJson]'s id is the NIP-01 hash of its contents and its sig is a
     * valid signature by its pubkey. False (fail closed) if the native library is absent.
     */
    fun verifyEvent(eventJson: String): Boolean =
        isLoaded && runCatching { verifyEventNative(eventJson) }.getOrDefault(false)

    /**
     * Mine a PoW nonce and sign the event.
     * Falls back to signing without PoW if maxAttempts is exhausted.
     */
    external fun mineAndSignEvent(
        eventJson: String,
        secretKeyHex: String,
        difficulty: Int,
        maxAttempts: Int,
    ): String?

    /** Generate a new Nostr keypair. Returns "secretKeyHex:publicKeyHex". */
    external fun generateKeyPair(): String?

    /** Derive the public key hex from a secret key hex. */
    external fun getPublicKey(secretKeyHex: String): String?

    // -----------------------------------------------------------------------
    // NIP-04 encryption (legacy AES-256-CBC)
    // -----------------------------------------------------------------------

    external fun encryptNIP04(plaintext: String, pubkey: String, privkey: String): String?
    external fun decryptNIP04(ciphertext: String, pubkey: String, privkey: String): String?

    // -----------------------------------------------------------------------
    // NIP-44 encryption (ChaCha20-Poly1305)
    // -----------------------------------------------------------------------

    external fun encryptNIP44(plaintext: String, pubkey: String, privkey: String): String?
    external fun decryptNIP44(ciphertext: String, pubkey: String, privkey: String): String?

    // -----------------------------------------------------------------------
    // NIP-49 key encryption (scrypt + XChaCha20-Poly1305)
    // -----------------------------------------------------------------------

    /** Encrypt an nsec (hex) with a password. Returns ncryptsec bech32 string. */
    external fun encryptNIP49(nsecHex: String, password: String): String?

    /** Decrypt an ncryptsec bech32 string with a password. Returns nsec hex. */
    external fun decryptNIP49(ncryptsec: String, password: String): String?

    // -----------------------------------------------------------------------
    // Bitcoin / Taproot
    // -----------------------------------------------------------------------

    /** Derive a P2TR (taproot) address from a hex public key. */
    external fun deriveTaprootAddress(hexPubKey: String): String?

    /** Fetch current fee estimates from mempool.space. Returns JSON. */
    external fun fetchFeeEstimates(): String?

    /**
     * Sweep all UTXOs from the Nostr-derived taproot address to [destAddr].
     * Returns JSON: {"txid":"...","amount":...,"fee":...} or {"error":"..."}.
     */
    external fun sweepToAddress(
        nsecHex: String,
        destAddr: String,
        feeRateSatsPerVB: Int,
    ): String?

    /**
     * [sweepToAddress] for a sweep the user confirmed at [totalSats] in
     * [utxoCount] outputs: signs only if the address still holds exactly that,
     * else returns {"error":"the balance changed since you checked it…"}.
     */
    external fun sweepSnapshotToAddress(
        nsecHex: String,
        destAddr: String,
        feeRateSatsPerVB: Int,
        totalSats: Long,
        utxoCount: Int,
    ): String?

    // -----------------------------------------------------------------------
    // NIP-46 Remote Signer
    // -----------------------------------------------------------------------

    /** Connect to a NIP-46 bunker. Returns the signer's public key hex, or null on failure. */
    external fun nip46Connect(clientSecretKey: String, bunkerUrl: String): String?

    /**
     * Logs in to a bunker and keeps its session in the background, without
     * making it the active signer: the owner's bunker while another account
     * is active, so the owner's relay AUTH ([nip46SignEventWith]) has a
     * session to sign through. A live session for that signer is a no-op.
     * Returns its user pubkey, or null on failure.
     */
    external fun nip46ConnectBackground(clientSecretKey: String, bunkerUrl: String): String?

    /** Disconnect from the NIP-46 bunker. */
    external fun nip46Disconnect()

    /** Sign an event via the remote signer. Returns signed event JSON. */
    external fun nip46SignEvent(eventJson: String): String?

    /**
     * Makes the live session for [signerPubkey] the active one and returns its
     * user pubkey, or null when there is no live session for it (log in with
     * [nip46Connect]). One session per signer is kept by the Go core (#168).
     */
    external fun nip46Activate(signerPubkey: String): String?

    /** Closes the session for one signer (wrong account, or dead). */
    external fun nip46Drop(signerPubkey: String)

    /**
     * Signs through [signerPubkey]'s live session without making it active
     * and without logging in. Null when there is no live session for it.
     */
    external fun nip46SignEventWith(signerPubkey: String, eventJson: String): String?

    /** Get the signer's public key. */
    external fun nip46GetPublicKey(): String?

    /** Encrypt via NIP-44 through the remote signer. */
    external fun nip46NIP44Encrypt(targetPubkey: String, plaintext: String): String?

    /** Decrypt via NIP-44 through the remote signer. */
    external fun nip46NIP44Decrypt(targetPubkey: String, ciphertext: String): String?

    /** Encrypt via NIP-04 through the remote signer. */
    external fun nip46NIP04Encrypt(targetPubkey: String, plaintext: String): String?

    /** Decrypt via NIP-04 through the remote signer. */
    external fun nip46NIP04Decrypt(targetPubkey: String, ciphertext: String): String?

    /** Ping the remote signer. Returns 0 on success, 1 on failure. */
    external fun nip46Ping(): Int

    /**
     * Waits up to [waitSeconds] for a signer's answer to our nostrconnect://
     * request on [relaysJson] (a JSON array), reading from [since] (unix
     * seconds). The answer must carry [secret]; returns the signer's hex
     * pubkey, or null when none came.
     */
    external fun nip46AwaitNostrConnect(
        clientSecretKey: String,
        relaysJson: String,
        secret: String,
        since: Long,
        waitSeconds: Int,
    ): String?

    /** Get pending auth URL from the NIP-46 session (consumed on read). */
    external fun nip46GetPendingAuthUrl(): String?

    // -----------------------------------------------------------------------
    // DVM
    // -----------------------------------------------------------------------

    /** Compute popular notes from the local relay. Returns JSON array. */
    external fun computePopularNotes(): String?

    /**
     * Catch Up: the newest post of each person in [followsJson] (a JSON array
     * of hex pubkeys), newest first. Same JSON as [computePopularNotes].
     */
    external fun computeCatchUpNotes(followsJson: String): String?

    /** Underrated: Popular turned over. Same JSON as [computePopularNotes]. */
    external fun computeUnderratedNotes(): String?

    // -----------------------------------------------------------------------
    // Web of trust rebuild
    // -----------------------------------------------------------------------

    /**
     * Rebuild the web of trust now (the WOT tab's refresh) instead of at the
     * next daily refresh. True when a rebuild started or was already running;
     * false when the relay isn't up or trust is off. Throws
     * UnsatisfiedLinkError on a library that predates it.
     * Maps to Go: RefreshWotC()
     */
    external fun refreshWot(): Boolean

    /**
     * [refreshWot] for a vault on an outside relay (Citrine): the embedded
     * relay isn't running, so this builds the web without it, reading your
     * own follow list from [relayURL]. Set the relay env first
     * ([ExternalWotRebuild]). Same answer and progress as [refreshWot].
     * Maps to Go: RefreshWotFromRelayC(relayURL)
     */
    external fun refreshWotFromRelay(relayURL: String): Boolean

    /**
     * How far the latest rebuild has got, as JSON (wot.Progress): running,
     * phase, batches, batchesDone, lists, found, new, size. See [com.nostrvault.data.model.WotRefreshProgress].
     * Maps to Go: WotRefreshProgressC()
     */
    external fun getWotRefreshProgress(): String?

    /**
     * The running (or last) rebuild's newcomers from index [from] on, as JSON
     * {"total": n, "pubkeys": [...]}. Pass the last total back in to get only
     * the people found since. See [com.nostrvault.data.model.WotNewcomers].
     * Maps to Go: WotNewcomersC(from)
     */
    external fun getWotNewcomers(from: Int): String?

    // -----------------------------------------------------------------------
    // Blocked people
    // -----------------------------------------------------------------------

    private external fun updateBlacklistNative(npubsJson: String)

    /**
     * Replaces the relay's live blacklist with [npubs] (every account's blocks
     * combined), so a block stops the relay storing, counting and notifying
     * about that person at once rather than at the next launch. Maps to Go:
     * UpdateBlacklistC. iOS: ConfigService.syncBlacklistToRelay.
     */
    fun updateBlacklist(npubs: List<String>) {
        if (!isLoaded) return
        try {
            updateBlacklistNative(RelayConfiguration.npubListJson(npubs))
        } catch (e: UnsatisfiedLinkError) {
            Log.w(TAG, "updateBlacklist unavailable: ${e.message}")
        }
    }

    // -----------------------------------------------------------------------
    // Follower ledger
    // -----------------------------------------------------------------------

    private external fun getFollowersNative(ownerHex: String): String?

    /**
     * The relay's follower ledger for [ownerHex] as JSON (a followers.Snapshot),
     * or `{"error": ...}` while the relay is stopped. Null when the native
     * library is absent or predates GetFollowersC.
     */
    fun getFollowers(ownerHex: String): String? =
        if (!isLoaded || ownerHex.isEmpty()) null
        else try {
            getFollowersNative(ownerHex)
        } catch (e: UnsatisfiedLinkError) {
            Log.w(TAG, "getFollowers unavailable: ${e.message}")
            null
        }

    /**
     * Poll the latest Go log message from the import process.
     * Returns the most recent log line, or null if nothing new.
     * Consumed on read (won't return the same message twice).
     */
    external fun getImportLog(): String?

    /**
     * The last import's IMPORT_RESULT line (haven-go import_result.go), read after startRelay(importMode = true)
     * returns; null before any import. Parse it with [com.nostrvault.service.ImportResult].
     */
    external fun getImportResult(): String?

    /** Every import job as JSON (haven-go ImportJobsC); null before the relay has a data dir. Parse with ImportJobs. */
    external fun importJobs(): String?

    /** RunImportJobC: 0 started · 1 unknown job · 2 busy (a job is running) · 3 relay not running. */
    external fun runImportJob(name: String): Int

    /** CancelImportJobC: 0 cancelling · 1 not running. */
    external fun cancelImportJob(name: String): Int

    /**
     * StartCopyFromC (docs/MESH_COPY_V2_CONTRACT.md): the mesh copy from the owner's device [peer] (its mesh npub)
     * through [base]; [startAuth] is base64 of this device's mesh-key-signed kind 27235 for the start, or "" to resume with the
     * token the engine holds. 0 started · 2 busy · 3 relay not running. Progress: `COPY` log lines.
     */
    external fun startCopyFrom(peer: String, base: String, startAuth: String): Int

    /** CopySyncC: one catch-up with a linked device [peer] through [base]. 0 started · 2 busy · 3 relay not running. */
    external fun copySync(peer: String, base: String): Int

    /** CopySyncNotesOnlyC: [copySync] for a light phone, notes, accounts, settings and web domains, no files. */
    external fun copySyncNotesOnly(peer: String, base: String): Int

    /**
     * RankPullC: one rank pull from the paired Mac or box [peer] through [base], with no first copy (haven-go
     * copyv2_rank_only.go). [startAuth] is base64 of this device's mesh-key-signed kind 27235 for the rank start.
     * 0 started · 2 busy · 3 relay not running. Ends with a `RANK_PULLED` log line.
     */
    external fun rankPull(peer: String, base: String, startAuth: String): Int

    /** CopyHeldPeersC: the paired devices this one copied from, a JSON array of mesh npubs. */
    external fun copyHeldPeers(): String?

    /** CopyRefusedPeersC: paired devices whose first copy stopped on a refused token, a JSON array of mesh npubs. */
    external fun copyRefusedPeers(): String?

    /**
     * SetMeshDevicesC (docs/MESH_COPY_V2_CONTRACT.md §2): this vault's mesh npub and its paired devices,
     * `{"self":"npub1…","devices":[{"npub":"npub1…","role":"phone"}]}`. Only these devices' mesh keys may start a copy
     * or use Blossom over the mesh; one that leaves the set loses its copy tokens at once. 0 set · 1 bad input (kept).
     */
    external fun setMeshDevices(devicesJson: String): Int

    private external fun nodeBindingNodeNative(eventJson: String, meshNpub: String): String?

    /**
     * The FIPS Node npub a binding (haven-go mesh_node_binding.go) binds to [meshNpub], or null when it is not a good
     * binding. Null (fail closed) without the native library.
     */
    fun nodeBindingNode(eventJson: String, meshNpub: String): String? =
        if (!isLoaded) null else runCatching { nodeBindingNodeNative(eventJson, meshNpub) }.getOrNull()?.takeIf { it.isNotEmpty() }

    /**
     * Moving in's Skip: stops the list history scan; what it found so far is
     * kept and the import carries on. True when a scan was running.
     * Maps to Go: SkipListHistoryScanC()
     */
    external fun skipListHistoryScan(): Boolean

    /**
     * "" (no scan this import), "scanning", or the scan's closing line
     * ([com.nostrvault.service.ListHistoryScan.status]).
     * Maps to Go: ListHistoryScanStatusC()
     */
    external fun listHistoryScanStatus(): String?

    /**
     * Poll the next "🔔NOTIFY|..." marker line from the dedicated, non-lossy
     * notification queue. Returns one line per call (consumed on read), or null
     * when the queue is empty. Drained by [LogStore] to raise local notifications.
     */
    external fun getNotifyLog(): String?

    /**
     * Drain every relay log line queued since the last call, oldest first,
     * joined by newlines; null when there are none. Unlike [getImportLog] this
     * drops nothing (up to the Go side's 1000-line cap), so [LogStore] uses it
     * for the console log.
     */
    external fun getLogLines(): String?

    /** Open websocket connections across all the relays. */
    external fun activeConnections(): Int

    // -----------------------------------------------------------------------
    // Bech32 encoding/decoding (pure Kotlin — no JNI needed)
    // -----------------------------------------------------------------------

    private const val BECH32_CHARSET = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"

    private fun bech32Polymod(values: IntArray): Int {
        var chk = 1
        for (v in values) {
            val b = chk ushr 25
            chk = ((chk and 0x1FFFFFF) shl 5) xor v
            if (b and 1 != 0) chk = chk xor 0x3B6A57B2.toInt()
            if (b and 2 != 0) chk = chk xor 0x26508E6D
            if (b and 4 != 0) chk = chk xor 0x1EA119FA
            if (b and 8 != 0) chk = chk xor 0x3D4233DD.toInt()
            if (b and 16 != 0) chk = chk xor 0x2A1462B3
        }
        return chk
    }

    private fun bech32HRPExpand(hrp: String): IntArray {
        val ret = IntArray(hrp.length * 2 + 1)
        for (i in hrp.indices) {
            ret[i] = hrp[i].code ushr 5
            ret[i + hrp.length + 1] = hrp[i].code and 31
        }
        return ret
    }

    private fun convertBits8to5(data: ByteArray): ByteArray {
        var acc = 0
        var bits = 0
        val result = mutableListOf<Byte>()
        for (b in data) {
            acc = (acc shl 8) or (b.toInt() and 0xFF)
            bits += 8
            while (bits >= 5) {
                bits -= 5
                result.add(((acc ushr bits) and 31).toByte())
            }
        }
        if (bits > 0) {
            result.add(((acc shl (5 - bits)) and 31).toByte())
        }
        return result.toByteArray()
    }

    private fun convertBits5to8(data: ByteArray): ByteArray {
        var acc = 0
        var bits = 0
        val result = mutableListOf<Byte>()
        for (v in data) {
            acc = (acc shl 5) or (v.toInt() and 31)
            bits += 5
            while (bits >= 8) {
                bits -= 8
                result.add(((acc ushr bits) and 0xFF).toByte())
            }
        }
        return result.toByteArray()
    }

    private fun bech32Encode(hrp: String, payload: ByteArray): String {
        val data5 = convertBits8to5(payload)
        val expanded = bech32HRPExpand(hrp)
        val values = IntArray(expanded.size + data5.size + 6)
        expanded.copyInto(values)
        for (i in data5.indices) values[expanded.size + i] = data5[i].toInt()
        val polymod = bech32Polymod(values) xor 1
        val checksum = ByteArray(6) { ((polymod ushr (5 * (5 - it))) and 31).toByte() }
        val combined = data5 + checksum
        return buildString(hrp.length + 1 + combined.size) {
            append(hrp)
            append('1')
            for (b in combined) append(BECH32_CHARSET[b.toInt() and 31])
        }
    }

    private fun bech32Decode(bech: String): Pair<String, ByteArray>? {
        val lower = bech.lowercase()
        val pos = lower.lastIndexOf('1')
        if (pos < 1 || pos + 7 > lower.length) return null
        val hrp = lower.substring(0, pos)
        val dataStr = lower.substring(pos + 1)
        val data5 = ByteArray(dataStr.length)
        for (i in dataStr.indices) {
            val idx = BECH32_CHARSET.indexOf(dataStr[i])
            if (idx < 0) return null
            data5[i] = idx.toByte()
        }
        val expanded = bech32HRPExpand(hrp)
        val values = IntArray(expanded.size + data5.size)
        expanded.copyInto(values)
        for (i in data5.indices) values[expanded.size + i] = data5[i].toInt()
        if (bech32Polymod(values) != 1) return null
        val payload = convertBits5to8(data5.copyOfRange(0, data5.size - 6))
        return Pair(hrp, payload)
    }

    private fun ByteArray.toHex(): String =
        joinToString("") { "%02x".format(it) }

    private fun hexToByteArray(hex: String): ByteArray? {
        if (hex.length % 2 != 0) return null
        return try {
            ByteArray(hex.length / 2) { hex.substring(it * 2, it * 2 + 2).toInt(16).toByte() }
        } catch (_: NumberFormatException) { null }
    }

    /** Decode an npub bech32 string to a hex public key. */
    fun decodeNpub(npub: String): String? {
        val (hrp, payload) = bech32Decode(npub) ?: return null
        if (hrp != "npub" || payload.size != 32) return null
        return payload.toHex()
    }

    /** Encode a hex public key to an npub bech32 string. */
    fun encodeNpub(hexPubkey: String): String? {
        val bytes = hexToByteArray(hexPubkey) ?: return null
        if (bytes.size != 32) return null
        return bech32Encode("npub", bytes)
    }

    /** Decode an nsec bech32 string to a hex secret key. */
    fun decodeNsec(nsec: String): String? {
        val (hrp, payload) = bech32Decode(nsec) ?: return null
        if (hrp != "nsec" || payload.size != 32) return null
        return payload.toHex()
    }

    /** Encode a hex secret key to an nsec bech32 string. */
    fun encodeNsec(hexSeckey: String): String? {
        val bytes = hexToByteArray(hexSeckey) ?: return null
        if (bytes.size != 32) return null
        return bech32Encode("nsec", bytes)
    }

    /**
     * Encode a hex public key, plus relay hints, to an nprofile bech32 string
     * (NIP-19 TLV: type 0 pubkey, type 1 per relay). Hints too long for one
     * TLV are dropped rather than failing the whole link.
     */
    fun encodeNprofile(hexPubkey: String, relays: List<String> = emptyList()): String? {
        val pubBytes = hexToByteArray(hexPubkey) ?: return null
        if (pubBytes.size != 32) return null
        val tlv = mutableListOf<Byte>()
        fun appendTLV(type: Int, value: ByteArray) {
            tlv.add(type.toByte())
            tlv.add(value.size.toByte())
            value.forEach { tlv.add(it) }
        }
        appendTLV(0, pubBytes)
        relays.map { it.toByteArray(Charsets.UTF_8) }.filter { it.size in 1..255 }.forEach { appendTLV(1, it) }
        return bech32Encode("nprofile", tlv.toByteArray())
    }

    /** Decode an nprofile bech32 string. Returns JSON: {"pubkey":"...","relays":[...]} */
    fun decodeNprofile(nprofile: String): String? {
        val (pubkey, relays) = nprofileParts(nprofile) ?: return null
        val relaysJson = relays.joinToString(",") { "\"${it.replace("\\", "\\\\").replace("\"", "\\\"")}\"" }
        return """{"pubkey":"$pubkey","relays":[$relaysJson]}"""
    }

    /** The hex pubkey an nprofile names, by the same rule as [decodeNprofile]. */
    fun decodeNprofilePubkey(nprofile: String): String? = nprofileParts(nprofile)?.first

    /**
     * The pubkey is the first type-0 entry that is exactly 32 bytes (iOS #186).
     * Taking any length, last one wins, let a crafted nprofile open a profile
     * for a key that isn't one.
     */
    private fun nprofileParts(nprofile: String): Pair<String, List<String>>? {
        val (hrp, payload) = bech32Decode(nprofile) ?: return null
        if (hrp != "nprofile") return null
        var pubkey: String? = null
        val relays = mutableListOf<String>()
        var i = 0
        while (i + 2 <= payload.size) {
            val type = payload[i].toInt() and 0xFF
            val length = payload[i + 1].toInt() and 0xFF
            i += 2
            if (i + length > payload.size) break
            val value = payload.copyOfRange(i, i + length)
            when (type) {
                0 -> if (pubkey == null && length == 32) pubkey = value.toHex()
                1 -> relays.add(String(value, Charsets.UTF_8))
            }
            i += length
        }
        return pubkey?.let { it to relays }
    }

    /** Decode a note1 bech32 string to a hex event ID. */
    fun decodeNote(note1: String): String? {
        val (hrp, payload) = bech32Decode(note1) ?: return null
        if (hrp != "note" || payload.size != 32) return null
        return payload.toHex()
    }

    /** Encode a hex event ID to a note1 bech32 string. */
    fun hexToNote1(hexEventId: String): String? {
        val bytes = hexToByteArray(hexEventId) ?: return null
        if (bytes.size != 32) return null
        return bech32Encode("note", bytes)
    }

    /**
     * Encode an event reference to an nevent1 bech32 string (NIP-19 TLV).
     * Mirrors iOS FeedNote.nevent: type 0 (event id), type 2 (author pubkey),
     * type 3 (kind, big-endian UInt32). No relay hints.
     */
    fun encodeNevent(hexEventId: String, hexPubkey: String, kind: Int): String? {
        val idBytes = hexToByteArray(hexEventId) ?: return null
        if (idBytes.size != 32) return null
        val pubBytes = hexToByteArray(hexPubkey) ?: return null
        if (pubBytes.size != 32) return null
        val tlv = mutableListOf<Byte>()
        fun appendTLV(type: Int, value: ByteArray) {
            tlv.add(type.toByte())
            tlv.add(value.size.toByte())
            value.forEach { tlv.add(it) }
        }
        appendTLV(0, idBytes)
        appendTLV(2, pubBytes)
        appendTLV(3, byteArrayOf(
            ((kind ushr 24) and 0xFF).toByte(),
            ((kind ushr 16) and 0xFF).toByte(),
            ((kind ushr 8) and 0xFF).toByte(),
            (kind and 0xFF).toByte(),
        ))
        return bech32Encode("nevent", tlv.toByteArray())
    }

    /** An `naddr1…` from its already-built TLV payload (see [com.nostrvault.data.model.GatedArticle.naddrTlv]). */
    fun encodeNaddrTlv(tlv: ByteArray): String = bech32Encode("naddr", tlv)

    /**
     * Encode an addressable event to an naddr1 bech32 string (NIP-19 TLV):
     * type 0 (d tag, UTF-8), type 2 (author pubkey), type 3 (kind). Mirrors
     * MarketListing.naddr on iOS. Null for a d tag too long for one TLV.
     */
    fun encodeNaddr(dTag: String, hexPubkey: String, kind: Int): String? {
        val dBytes = dTag.toByteArray(Charsets.UTF_8)
        if (dBytes.size > 255) return null
        val pubBytes = hexToByteArray(hexPubkey) ?: return null
        if (pubBytes.size != 32) return null
        val tlv = mutableListOf<Byte>()
        fun appendTLV(type: Int, value: ByteArray) {
            tlv.add(type.toByte())
            tlv.add(value.size.toByte())
            value.forEach { tlv.add(it) }
        }
        appendTLV(0, dBytes)
        appendTLV(2, pubBytes)
        appendTLV(3, byteArrayOf(
            ((kind ushr 24) and 0xFF).toByte(),
            ((kind ushr 16) and 0xFF).toByte(),
            ((kind ushr 8) and 0xFF).toByte(),
            (kind and 0xFF).toByte(),
        ))
        return bech32Encode("naddr", tlv.toByteArray())
    }

    /** Decode an nevent1 bech32 string. Returns the hex event ID (type 0 TLV). */
    fun decodeNevent(nevent1: String): String? {
        val (hrp, payload) = bech32Decode(nevent1) ?: return null
        if (hrp != "nevent") return null
        var i = 0
        while (i + 2 <= payload.size) {
            val type = payload[i].toInt() and 0xFF
            val length = payload[i + 1].toInt() and 0xFF
            i += 2
            if (i + length > payload.size) break
            if (type == 0 && length == 32) {
                return payload.copyOfRange(i, i + length).toHex()
            }
            i += length
        }
        return null
    }

    /** Decode an nevent1 bech32 string to its id and author ([QuoteRef.eventPointerFromNeventTlv]). */
    fun decodeNeventPointer(nevent1: String): QuoteRef.EventPointer? {
        val (hrp, payload) = bech32Decode(nevent1) ?: return null
        if (hrp != "nevent") return null
        return QuoteRef.eventPointerFromNeventTlv(payload)
    }

    /**
     * Decode an naddr1 bech32 string to the address it names (NIP-19 TLV).
     * The TLV rules, and why each malformed case names nothing, are on
     * [QuoteRef.coordinateFromNaddrTlv].
     */
    fun decodeNaddr(naddr1: String): QuoteRef.Coordinate? {
        val (hrp, payload) = bech32Decode(naddr1) ?: return null
        if (hrp != "naddr") return null
        return QuoteRef.coordinateFromNaddrTlv(payload)
    }

    // -----------------------------------------------------------------------
    // Kotlin convenience aliases
    // -----------------------------------------------------------------------

    /** Alias for generateKeyPair() matching the naming used by setup screens. */
    fun generateKeypair(): String? = generateKeyPair()

    /** Convert nsec bech32 to hex secret key. */
    fun nsecToHex(nsec: String): String? = decodeNsec(nsec)

    /** Convert hex public key to npub bech32. */
    fun hexToNpub(hex: String): String? = encodeNpub(hex)
}
