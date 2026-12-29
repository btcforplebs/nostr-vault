package com.nostrvault.data.local

import android.content.Context
import android.util.Log
import com.nostrvault.data.model.BlockedPeople
import com.nostrvault.data.model.UnpublishedBlocks
import com.nostrvault.data.remote.LocalTls
import com.nostrvault.relay.AccountBunkerConfig
import com.nostrvault.relay.DamusDefaults
import com.nostrvault.relay.DeadRelays
import com.nostrvault.relay.VaultSeedRelays
import com.nostrvault.relay.HavenBridge
import com.nostrvault.relay.HavenConfig
import com.nostrvault.relay.RelayConfigApplier
import com.nostrvault.relay.RelayBlocklist
import com.nostrvault.relay.RelayConfiguration
import com.nostrvault.relay.RelayForegroundService
import com.nostrvault.service.ContactManager
import com.nostrvault.service.FreshAccountKeys
import com.nostrvault.service.InterestListService
import com.nostrvault.service.ListMerge
import com.nostrvault.service.ListWipeWatcher
import com.nostrvault.service.OwnListEdits
import com.nostrvault.service.NIP46Service
import com.nostrvault.service.SignerRouting
import com.nostrvault.service.audio.ValueStreamSwitches
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.mapNotNull
import kotlinx.coroutines.flow.runningFold
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.encodeToString
import com.nostrvault.relay.takingInDesktopVaultSlot
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.encodeToJsonElement
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import java.io.File
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import javax.inject.Inject
import javax.inject.Singleton

/**
 * Port of ConfigService.swift persistence layer.
 * Uses JSON file persistence (matching iOS approach) with StateFlow
 * for reactive config updates.
 *
 * Complex config properties (relay URLs, account management, etc.) are
 * stored in HavenConfig and serialized to config.json.
 */
@Singleton
class ConfigStore @Inject constructor(
    @ApplicationContext private val context: Context,
) {
    private val json = Json { ignoreUnknownKeys = true; prettyPrint = true }
    private val configFile get() = File(context.filesDir, CONFIG_FILE)

    private val _config = MutableStateFlow(HavenConfig())
    val config: StateFlow<HavenConfig> = _config.asStateFlow()

    /** Whether the saved config was read in this process. Until then [config] holds plain defaults, with no account. */
    private val _loaded = MutableStateFlow(false)
    val loaded: StateFlow<Boolean> = _loaded.asStateFlow()

    /** One write at a time, each of the config as it is then, so the last write is the newest. */
    private val saveLock = Mutex()

    /** Where the owner's secret key is kept, by hex pubkey. Tests put their own here. */
    internal interface KeyVault {
        fun read(hexPubkey: String): String?
        fun write(hexKey: String, hexPubkey: String): Boolean
        /** Factory reset: the owner's key and passwords, and any store set aside. */
        fun forgetOwner(hexPubkey: String?, npub: String)
        /** Factory reset: every other key the store holds (added accounts, their passwords, the mesh identity). */
        fun forgetEverything() {}
    }

    /** Where the config's secrets are kept (ConfigSecrets), by account. Tests put their own here. */
    internal interface SecretVault {
        fun read(account: String): String?
        fun write(account: String, value: String): Boolean
        fun delete(account: String): Boolean
    }

    internal var secretVault: SecretVault = object : SecretVault {
        override fun read(account: String): String? {
            CredentialStore.init(context)
            return CredentialStore.getConfigSecret(account)
        }
        override fun write(account: String, value: String): Boolean {
            CredentialStore.init(context)
            return CredentialStore.storeConfigSecret(value, account)
        }
        override fun delete(account: String): Boolean {
            CredentialStore.init(context)
            return CredentialStore.deleteConfigSecret(account)
        }
    }

    /** What [secretVault] is known to hold. */
    @Volatile private var secretSync = ConfigSecretSync()
    /** Accounts whose secret [secretVault] holds now, left out of the file. */
    @Volatile private var secretsInVault: Set<String> = emptySet()
    /** Secrets the file held as plaintext at load: scrubbed from set-aside copies once stored. */
    private val plaintextSecrets = java.util.Collections.synchronizedSet(mutableSetOf<String>())

    internal var keyVault: KeyVault = object : KeyVault {
        override fun read(hexPubkey: String): String? {
            CredentialStore.init(context)
            return CredentialStore.getNsec(hexPubkey)
        }
        override fun write(hexKey: String, hexPubkey: String): Boolean {
            CredentialStore.init(context)
            return CredentialStore.saveNsec(hexKey, hexPubkey)
        }
        override fun forgetOwner(hexPubkey: String?, npub: String) {
            CredentialStore.init(context)
            hexPubkey?.let { CredentialStore.deleteNsec(it) }
            if (npub.isNotEmpty()) CredentialStore.deleteKeychainPassword(npub)
            CredentialStore.deleteOwnerPassword()
            CredentialStore.deleteSetAside(context)
        }
        override fun forgetEverything() {
            CredentialStore.init(context)
            CredentialStore.wipeAll()
        }
    }

    /** A secret key's hex pubkey, for a key whose config names no owner. Tests put their own here. */
    internal var publicKeyOf: (String) -> String? = { key ->
        try { if (HavenBridge.isLoaded) HavenBridge.getPublicKey(key) else null } catch (_: Throwable) { null }
    }

    /**
     * Empties a SharedPreferences file by name, at once (commit, not apply): Factory Reset relaunches the app right
     * after. Tests put their own here.
     */
    internal var clearPrefs: (String) -> Unit = { name ->
        context.getSharedPreferences(name, Context.MODE_PRIVATE).edit().clear().commit()
    }

    /**
     * Factory Reset, outside filesDir: the cache folder and every SharedPreferences file (tutorials, notification
     * ledgers, relay followers…). Tests put their own here.
     */
    internal var wipeOutsideFiles: () -> Unit = {
        context.cacheDir?.listFiles()?.forEach { it.deleteRecursively() }
        context.filesDir.parentFile?.let { File(it, "shared_prefs") }?.listFiles()?.forEach { prefsFile ->
            context.getSharedPreferences(prefsFile.name.removeSuffix(".xml"), Context.MODE_PRIVATE).edit().clear().commit()
        }
    }

    /** (pubkey, key) known to be in [keyVault], so a save need not write it again. */
    @Volatile private var vaulted: Pair<String, String>? = null

    init {
        RelayBlocklist.source = { _config.value.blockedRelays }
        LocalTls.pinFile = File(context.filesDir, "local_tls_pins.json")
    }

    private val _activeAccountHexPubkey = MutableStateFlow("")
    val activeAccountHexPubkey: StateFlow<String> = _activeAccountHexPubkey.asStateFlow()

    /**
     * Each switch of the active account, as its hex pubkey. Leaves out the
     * current value and setup's first account ("" → X), which is not a switch.
     */
    val accountSwitches: Flow<String> = activeAccountHexPubkey
        .runningFold(null as String? to null as String?) { pair, hex -> pair.second to hex }
        .mapNotNull { (previous, current) ->
            current?.takeIf { previous != null && isAccountSwitch(previous, it) }
        }

    private val _isSwitchingAccount = MutableStateFlow(false)
    val isSwitchingAccount: StateFlow<Boolean> = _isSwitchingAccount.asStateFlow()

    /**
     * Restarts the embedded relay after a save that changes how it would
     * start; every other save is a no-op for it. Lives here, at the one place
     * config is saved, so no settings screen needs a "restart to apply" step.
     */
    val relayApplier = RelayConfigApplier(
        scope = CoroutineScope(SupervisorJob() + Dispatchers.Default),
        now = { android.os.SystemClock.elapsedRealtime() },
        launchedInputs = { RelayForegroundService.launchedInputs },
        // Compare only (P6): a save never dials the mesh or takes the background dial's hand-over.
        inputsFor = { RelayConfiguration.comparedInputs(it, File(context.filesDir, "relay_data")) },
        restart = { RelayForegroundService.restartForSavedConfig() },
    )

    /**
     * The saved config is read before anything changes it. A process Android starts for a widget, a job or the relay
     * has no screen to read it, and a change made to the defaults was saved over the owner's account.
     */
    @Synchronized
    private fun loadFirst() {
        if (!_loaded.value) reload()
    }

    /**
     * For what starts the app: the screen, a boot, the relay. Read once per process, since what is in memory is newer
     * than the file while a save is on its way: read again then, a linked device's change was undone and the old
     * settings went out as the newest. An owner's key the credential store couldn't give at first is asked for again.
     */
    @Synchronized
    fun loadIfNeeded() {
        if (!_loaded.value) return reload()
        val now = _config.value
        if (now.ownerHexKey != null) return
        val key = hexPubkey(now.ownerNpub)?.let { pub -> try { keyVault.read(pub) } catch (_: Exception) { null } } ?: return
        _config.update { if (it.ownerNpub == now.ownerNpub && it.ownerHexKey == null) it.copy(ownerHexKey = key) else it }
    }

    /** Load config from disk or create defaults. */
    @Synchronized
    fun reload() {
        // Older builds saved the owner's key in the file; it moves to the
        // vault on the save below.
        var keyInFile: String? = null
        var loaded = try {
            if (configFile.exists()) {
                val text = configFile.readText()
                keyInFile = ownerHexKeyIn(text)
                json.decodeFromString<HavenConfig>(text).let {
                    // A Vault list that read as empty because it is not a list: migrate the slot again (Tron S1, #2499).
                    if (com.nostrvault.relay.DesktopVaultsRules.unreadableList(text)) it.copy(desktopVaultsSlot = null) else it
                }
            } else {
                HavenConfig.newInstall()
            }
        } catch (e: Exception) {
            // Setup starts over, but the file is kept for recovery rather
            // than overwritten by setup's first save.
            setAsideUnreadable(e)
            keyInFile = null
            HavenConfig()
        }
        // The wallet and signer-link secrets (ConfigSecrets): filled in from the
        // credential store; any the file still holds move there on the save below.
        val secretsInFile = ConfigSecrets.of(loaded).values
        plaintextSecrets += secretsInFile
        val stored = mutableMapOf<String, String>()
        loaded = ConfigSecrets.attach(loaded) { account ->
            val value = try { secretVault.read(account) } catch (_: Exception) { null }
            value?.let { stored[account] = it }
            value
        }
        secretSync = ConfigSecretSync(stored)
        loaded = loaded.copy(
            ownerHexKey = keyInFile ?: hexPubkey(loaded.ownerNpub)?.let { pub ->
                try { keyVault.read(pub) } catch (_: Exception) { null }
            },
        )

        // Compact View is gone (2026-11-11): a saved "condensed" feed becomes
        // expanded. The layout only: a copied settings file brought "condensed"
        // back on every launch and turning replies off with it kept them off
        // (11/14). Saved below, so it runs once.
        val condensedLayouts = com.nostrvault.data.model.FeedLayoutMode.migrateCondensed(loaded.feedLayoutModes)
        condensedLayouts?.let { loaded = loaded.copy(feedLayoutModes = it) }
        // Once: replies that loop left off come back on.
        val repliesBackOn = !loaded.repliesBackOnV1
        if (repliesBackOn) loaded = loaded.copy(showReplies = true, repliesBackOnV1 = true)
        // Once (2026-12-11): Following's public relays turn on for everyone,
        // whatever the old card's answer was. Turned off later, they stay off.
        val publicFallbackOn = !loaded.followingPublicFallbackOnV1
        if (publicFallbackOn) loaded = loaded.copy(followingPublicFallback = true, followingPublicFallbackOnV1 = true)

        // Ensure runtime paths are always populated — these are derived from the
        // app's filesystem and intentionally not persisted, but every service that
        // reads config.relayDataDir depends on them being present.
        val relayDir = File(context.filesDir, "relay_data")
        loaded = loaded.copy(
            relayDataDir = relayDir.absolutePath,
            appSupportDir = context.filesDir.absolutePath,
        )

        // Drop former default mirrors that no longer exist (kylezien is NXDOMAIN,
        // satellite's CDN is dead — verified 2026-07). Configs written by old
        // builds may still carry them; they fail every upload and add timeout
        // latency to every post.
        val defunctMirrorHosts = listOf("blossom.kylezien.com", "cdn.satellite.earth")
        val liveMirrors = loaded.blossomMirrors.filterNot { mirror ->
            defunctMirrorHosts.any { mirror.contains(it, ignoreCase = true) }
        }
        if (liveMirrors.size != loaded.blossomMirrors.size) {
            loaded = loaded.copy(blossomMirrors = liveMirrors)
        }

        // Same for relays that went dark after they were defaults; a saved
        // list that names them stays saved, so they are removed here, once.
        loaded = DeadRelays.droppingOnce(loaded, File(context.filesDir, "dead_relays_pruned"))
        // And relay.damus.io from an untouched default import list (it bans busy IPs).
        // Saved below: the marker means it never runs again, so the file must change too.
        val beforeDamus = loaded
        loaded = DamusDefaults.droppingOnce(loaded, File(context.filesDir, "damus_import_dropped"))
        // The vault reads the owner's own list; saved import seeds keep only their picks.
        loaded = VaultSeedRelays.keepingOnlyPicks(loaded)
        val droppedDamus = loaded !== beforeDamus

        // Multi-account migration: seed the owner's signing mode so
        // activeSigningMode() is stable for legacy single-owner configs. The
        // owner is synthesized by allAccountNpubs(), so it is NOT added to
        // accountNpubs (which is the non-owner roster). whitelistedNpubs is the
        // relay/follow list and is intentionally never migrated here.
        if (loaded.ownerNpub.isNotEmpty() && loaded.ownerNpub !in loaded.accountSigningModes) {
            loaded = loaded.copy(
                accountSigningModes = loaded.accountSigningModes + (loaded.ownerNpub to loaded.signingMode),
            )
        }

        // Undo what the old Discover Accounts step did: it saved the people
        // picked there into whitelistedNpubs, which the account switcher lists,
        // instead of following them. Remove those starter-pack npubs unless
        // this device can sign for one, i.e. it was added on purpose.
        var removedStarterPicks = false
        val whitelisted = loaded.whitelistedNpubs
        if (!whitelisted.isNullOrEmpty()) {
            val kept = ContactManager.accountsWithoutStarterPackPicks(whitelisted) { npub ->
                npub in loaded.accountNpubs ||
                    loaded.accountBunkerConfigs[npub] != null ||
                    deviceHoldsKey(npub)
            }
            if (kept.size != whitelisted.size) {
                loaded = loaded.copy(whitelistedNpubs = kept)
                Log.i("ConfigStore", "removed ${whitelisted.size - kept.size} starter-pack account(s) that setup added by mistake")
                removedStarterPicks = true
            }
        }

        ownerKeyFromFile = keyInFile
        // The one-slot Mac setting into the desktop Vault list, once (plan §3); setConfig keeps it in step after.
        val withVaults = loaded.takingInDesktopVaultSlot()
        val vaultsTaken = withVaults != loaded
        loaded = withVaults
        setConfig(loaded)
        _loaded.value = true
        // Only the accounts there now keep the old streaming switch.
        ValueStreamSwitches.convertOnce(context, loaded)
        if (vaultsTaken || removedStarterPicks || droppedDamus || condensedLayouts != null || repliesBackOn || publicFallbackOn || keyInFile != null || secretsInFile.isNotEmpty()) CoroutineScope(Dispatchers.IO).launch { save() }

    }

    /**
     * Every config write goes through here, so [activeAccountHexPubkey] always
     * names the account the config does: the active account, or the owner when
     * none is set (as after removing the active account). While setup has no
     * owner yet the value setup chose with [setActiveAccount] is kept; an
     * account that can't be decoded clears it.
     */
    private fun setConfig(newConfig: HavenConfig) {
        // The old Haven relay field still edits the slot until P7: the Vault from it follows (DesktopVaultsRules).
        val new = newConfig.takingInDesktopVaultSlot()
        val oldBlocked = _config.value.allBlockedNpubsAcrossAccounts()
        _config.value = new
        // Any block or unblock, on any account, from any path (Block button,
        // a mute list synced from another device): the relay hears it now.
        val blocked = new.allBlockedNpubsAcrossAccounts()
        if (blocked != oldBlocked) HavenBridge.updateBlacklist(blocked)
        val npub = new.activeOrOwnerNpub()
        val hex = when {
            npub.startsWith("npub1") -> HavenBridge.decodeNpub(npub).orEmpty()
            // Older configs can hold the account as raw hex.
            npub.length == 64 && npub.all { it in '0'..'9' || it in 'a'..'f' } -> npub
            else -> ""
        }
        // No account named yet (setup): keep what setup set. An account that
        // can't be decoded clears the value, so nothing signs as the account
        // before it.
        if (npub.isBlank()) return
        if (hex != _activeAccountHexPubkey.value) setActiveAccount(hex)
    }

    /**
     * Whether a key for [npub] is stored on this device. A store that can't be
     * read counts as holding one, so the starter-pack cleanup never removes an
     * account it couldn't check.
     */
    private fun deviceHoldsKey(npub: String): Boolean = try {
        val hex = HavenBridge.decodeNpub(npub)
        CredentialStore.getCredentialHexKey(npub) != null ||
            (hex != null && CredentialStore.getNsec(hex) != null)
    } catch (_: Throwable) {
        true
    }

    /**
     * Persist current config to disk: to a temp file, then renamed over the
     * old one, so a kill or a full disk mid-write leaves the old file whole.
     */
    suspend fun save(): Boolean = withContext(Dispatchers.IO) {
        loadFirst()
        saveLock.withLock {
            val cfg = _config.value
            try {
                val secrets = ConfigSecrets.of(cfg)
                val store = { account: String, value: String -> try { secretVault.write(account, value) } catch (_: Exception) { false } }
                val delete = { account: String -> try { secretVault.delete(account) } catch (_: Exception) { false } }
                // A dropped secret goes only once the file no longer needs it (below).
                secretsInVault = secretSync.sync(secrets, store) { it in secrets && delete(it) }
                val keepInFile = vaultOwnerKeyForSave(cfg)
                val onDisk = ConfigSecrets.stripped(cfg, secretsInVault)
                val tmp = File(configFile.parentFile, configFile.name + ".tmp")
                tmp.outputStream().use { out ->
                    out.write(encodeForDisk(onDisk, keepInFile).toByteArray())
                    out.fd.sync()
                }
                Files.move(tmp.toPath(), configFile.toPath(), StandardCopyOption.ATOMIC_MOVE)
                secretSync.sync(secrets, store, delete)
                scrubSetAsideCopies(cfg)
                true
            } catch (e: Exception) {
                Log.e("ConfigStore", "config save failed: ${e.message}")
                false
            }
        }
    }

    /**
     * Secrets the file held as plaintext come out of the copies set aside
     * beside it (`.unreadable-<ms>`) once the file is written without them:
     * each one the store now holds, and each one the config no longer has at
     * all (a wallet since disconnected or replaced).
     */
    private fun scrubSetAsideCopies(cfg: HavenConfig) {
        if (plaintextSecrets.isEmpty()) return
        val held = secretsInVault.mapNotNull { secretSync.synced[it] }.toSet()
        val live = ConfigSecrets.of(cfg).values.toSet()
        val done = synchronized(plaintextSecrets) { plaintextSecrets.filter { it in held || it !in live } }
        if (done.isEmpty()) return
        for (copy in setAsideCopies()) {
            try {
                val text = copy.readText()
                val scrubbed = ConfigSecrets.scrub(text, done)
                if (scrubbed != text) copy.writeText(scrubbed)
            } catch (e: Exception) {
                Log.e("ConfigStore", "could not scrub ${copy.name}: ${e.message}")
                return
            }
        }
        plaintextSecrets -= done.toSet()
    }

    private fun setAsideCopies(): List<File> =
        configFile.parentFile?.listFiles()?.filter { it.name.startsWith(CONFIG_SET_ASIDE) }.orEmpty()

    private val _ownerKeyNotSaved = MutableStateFlow(false)

    /**
     * True while the owner's key could not go into the credential store: it is
     * then only in memory and gone when the app closes. The app warns
     * (OwnerKeyNotSavedDialog); the key is never written to the config file
     * instead.
     */
    val ownerKeyNotSaved: StateFlow<Boolean> = _ownerKeyNotSaved.asStateFlow()

    /**
     * The owner key an older build left in the file at load. Older builds only
     * left it there when the credential store refused it, so for those installs
     * the file is the only copy on disk: it stays in the file until the store
     * takes it.
     */
    @Volatile private var ownerKeyFromFile: String? = null

    /**
     * Puts the owner's key in [keyVault]. A different key the vault already
     * holds for the owner is never overwritten. A key is never added to the
     * file: one the vault can't take is in memory only ([ownerKeyNotSaved]).
     * The one exception is a key an older build left in the file
     * ([ownerKeyFromFile]): returned here so it is written back, until the
     * vault takes it and it comes out.
     */
    private fun vaultOwnerKeyForSave(cfg: HavenConfig): String? {
        val key = cfg.ownerHexKey
        val saved = key == null || vaultOwnerKey(key, cfg.ownerNpub)
        _ownerKeyNotSaved.value = !saved
        if (saved) {
            ownerKeyFromFile = null
            return null
        }
        if (key == ownerKeyFromFile) {
            Log.w("ConfigStore", "owner key not stored in the credential store; left in config where an older build put it")
            return key
        }
        Log.w("ConfigStore", "owner key not stored in the credential store; kept in memory only")
        return null
    }

    /** Whether [key] is now in [keyVault], under [ownerNpub] or else its own pubkey. */
    private fun vaultOwnerKey(key: String, ownerNpub: String): Boolean {
        val pub = hexPubkey(ownerNpub) ?: publicKeyOf(key) ?: return false
        if (vaulted == pub to key) return true
        val stored = try {
            val existing = keyVault.read(pub)
            existing == key || (existing == null && keyVault.write(key, pub))
        } catch (_: Exception) {
            false
        }
        if (stored) vaulted = pub to key
        return stored
    }

    private fun encodeForDisk(cfg: HavenConfig, ownerKey: String?): String {
        if (ownerKey == null) return json.encodeToString(cfg)
        val fields = json.encodeToJsonElement(cfg).jsonObject
        return json.encodeToString(JsonObject(fields + (OWNER_KEY_FIELD to JsonPrimitive(ownerKey))))
    }

    private fun ownerHexKeyIn(text: String): String? = try {
        json.parseToJsonElement(text).jsonObject[OWNER_KEY_FIELD]?.jsonPrimitive?.contentOrNull
    } catch (_: Exception) {
        null
    }

    /**
     * Keeps an unreadable config as `.unreadable-<ms>`. An owner key in it
     * is moved to [keyVault] and blanked in the copy; one the vault can't
     * take stays in the copy rather than be lost.
     */
    private fun setAsideUnreadable(e: Exception) {
        Log.e("ConfigStore", "config unreadable, setting it aside: ${e.message}")
        try {
            if (!configFile.exists()) return
            val aside = File(configFile.parentFile, "$CONFIG_SET_ASIDE${System.currentTimeMillis()}")
            val text = try { configFile.readText() } catch (_: Exception) { null }
            val key = text?.let { OWNER_KEY_IN_TEXT.find(it)?.groupValues?.get(1) }
            if (text != null && key != null && vaultOwnerKey(key, ownerNpubIn(text))) {
                aside.writeText(text.replace(OWNER_KEY_IN_TEXT, "\"$OWNER_KEY_FIELD\": null"))
                configFile.delete()
            } else {
                configFile.renameTo(aside)
            }
        } catch (_: Exception) { }
    }

    private fun ownerNpubIn(text: String): String =
        Regex("\"ownerNpub\"\\s*:\\s*\"([^\"]*)\"").find(text)?.groupValues?.get(1).orEmpty()

    /** Update config and auto-save (suspend). */
    suspend fun updateAsync(transform: (HavenConfig) -> HavenConfig) {
        loadFirst()
        setConfig(transform(_config.value))
        save()
        relayApplier.configSaved(_config.value)
        meshVaultDialAfterSave()
    }

    /** A save no longer dials the mesh (P6): Mesh turned on or a Mac paired gets its dial here. */
    private fun meshVaultDialAfterSave() {
        com.nostrvault.relay.MeshVaultDial.afterStart(_config.value, latest = { _config.value }, fromSave = true)
    }

    /** Update config synchronously (saves in background). */
    fun update(transform: (HavenConfig) -> HavenConfig) {
        loadFirst()
        setConfig(transform(_config.value))
        kotlinx.coroutines.CoroutineScope(Dispatchers.IO).launch {
            save()
            // After the write: the relay re-reads the config from disk.
            relayApplier.configSaved(_config.value)
            meshVaultDialAfterSave()
        }
    }

    /** Set active account pubkey. */
    fun setActiveAccount(hexPubkey: String) {
        val before = _activeAccountHexPubkey.value
        _activeAccountHexPubkey.value = hexPubkey
        // A sign the account before is still waiting for stops here, not once its signer answers.
        if (isAccountSwitch(before, hexPubkey)) com.nostrvault.service.NIP46SignRetries.accountSwitched()
    }

    fun setSwitchingAccount(switching: Boolean) {
        _isSwitchingAccount.value = switching
    }

    // ── Blocked (per active-or-owner account) ──────────────
    // Mirror of iOS ConfigService.blockProfile/unblockProfile.
    // These mutate config only; callers that want the change
    // reflected on the network should publish the kind-10000 mute list afterwards.

    /** Block an npub for the active account. No-op if already blocked. */
    fun blockProfile(npub: String) {
        update { cfg ->
            val key = cfg.activeOrOwnerNpub()
            val current = cfg.publicBlockedFor(key)
            if (npub in cfg.blockedFor(key)) cfg
            else cfg.copy(
                blockedNpubsPerAccount = cfg.blockedNpubsPerAccount + (key to (current + npub)),
                unpublishedBlocksPerAccount = UnpublishedBlocks.adding(cfg, key, npub),
            )
        }
    }

    /** Unblock an npub for the active account. See [BlockedPeople.unblock]. */
    fun unblockProfile(npub: String) {
        update { BlockedPeople.unblock(it, npub) }
    }

    // ── Multi-account management ──────────────────────────────────────
    // Mirrors iOS ConfigService account handling. The owner is account[0]
    // (synthesized by HavenConfig.allAccountNpubs()); accountNpubs holds the
    // additional accounts. NIP-46 uses a single Go bunker session, so switching
    // disconnects the previous account's signer and reconnects the new one.

    /**
     * Switch the active account. Pass null/empty/owner-npub to return to the
     * owner. Updates both activeAccountNpub and the active hex pubkey flow
     * (fixing the prior desync where guests stayed view-only), and reconnects
     * the NIP-46 bunker if the target account uses remote signing.
     */
    suspend fun switchActiveAccount(npub: String?) {
        val cfg = _config.value
        val target = (npub ?: "").trim()
        val newValue = if (target == cfg.ownerNpub) "" else target
        val currentActive = cfg.activeAccountNpub?.trim().orEmpty()
        if (newValue == currentActive) return

        // The previous account's signer session stays connected in the
        // background (switching back is then instant); only stop treating it
        // as the active signer.
        val prevNpub = cfg.activeOrOwnerNpub()
        if (cfg.bunkerConfig(prevNpub) != null && NIP46Service.isConnected.value) {
            NIP46Service.detachForAccountSwitch()
        }

        setSwitchingAccount(true)
        try {
            // Also moves activeAccountHexPubkey (see setConfig).
            updateAsync { it.copy(activeAccountNpub = newValue.ifEmpty { null }) }

            val newCfg = _config.value
            if (newCfg.activeSigningMode() == "nip46") {
                newCfg.bunkerConfig(newCfg.activeOrOwnerNpub())?.let {
                    // Checked against the account: a signer answering as any
                    // other key is dropped, never kept as connected.
                    NIP46Service.connectForAccount(it, _activeAccountHexPubkey.value)
                }
            }
            // The owner's bunker when another account is now active: opened in
            // the background, off the switch, so the owner's relay AUTH (the
            // DMs' /chat) has a session. The DM AUTH path does the same on its
            // own challenge; this just starts the login early.
            val ownerHex = HavenBridge.decodeNpub(newCfg.ownerNpub).orEmpty()
            SignerRouting.ownerBunkerToWarm(newCfg, ownerHex, _activeAccountHexPubkey.value)?.let { bunker ->
                CoroutineScope(Dispatchers.IO).launch { NIP46Service.connectInBackground(bunker, ownerHex) }
            }
        } finally {
            setSwitchingAccount(false)
        }
    }

    fun addAccount(npub: String) = update { cfg ->
        if (npub.isEmpty() || npub == cfg.ownerNpub || npub in cfg.accountNpubs) cfg
        else cfg.copy(accountNpubs = cfg.accountNpubs + npub)
    }

    /**
     * Removes an added account. If it is the one in use, the app switches
     * back to the owner through [switchActiveAccount], as on iOS, so the
     * owner's signer is reconnected rather than the active key just cleared.
     */
    suspend fun removeAccount(npub: String) {
        NIP46Service.sessionToClose(_config.value.accountBunkerConfigs[npub], null)?.let(NIP46Service::dropSession)
        // Switch away only after its signer session is gone: the owner's
        // connect can share that session (iOS AccountsSettingsView).
        if (_config.value.activeAccountNpub?.trim() == npub) switchActiveAccount(null)
        update { cfg ->
            cfg.copy(
                accountNpubs = cfg.accountNpubs.filter { it != npub },
                accountBunkerConfigs = cfg.accountBunkerConfigs - npub,
                accountSigningModes = cfg.accountSigningModes - npub,
                publishRelayListPerAccount = cfg.publishRelayListPerAccount - npub,
                reachPerAccount = cfg.reachPerAccount - npub,
                relayListsPerAccount = cfg.relayListsPerAccount - npub,
                activeAccountNpub = if (cfg.activeAccountNpub == npub) null else cfg.activeAccountNpub,
            )
        }
    }

    /**
     * The accounts pairing links on: the owner, plus every added account with a stored key or a signer (Amber or a
     * bunker). Look-only accounts are left out ([com.nostrvault.fips.MeshPairing.signingAccounts]). A key store that
     * can't be read counts as no key here: pairing never links on a guess.
     */
    fun signingAccountNpubs(): List<String> {
        val cfg = _config.value
        return com.nostrvault.fips.MeshPairing.signingAccounts(cfg.ownerNpub, cfg.allAccountNpubs()) { npub ->
            com.nostrvault.relay.VaultWhitelist.canSignHere(cfg, npub)
        }
    }

    /**
     * A key was stored or deleted outside a config save: the vault's whitelist ([com.nostrvault.relay.VaultWhitelist])
     * may have changed, so the relay restarts if it would now start differently, as after a save.
     */
    fun accountKeysChanged() = relayApplier.configSaved(_config.value)

    fun setSigningMode(npub: String, mode: String) =
        update { it.copy(accountSigningModes = it.accountSigningModes + (npub to mode)) }

    fun setBunkerConfig(npub: String, bunker: AccountBunkerConfig) {
        // Paired again with another signer: close the old live session, or it
        // lingers (and, if it was the active one, keeps answering).
        NIP46Service.sessionToClose(_config.value.accountBunkerConfigs[npub], bunker)?.let(NIP46Service::dropSession)
        update { it.copy(accountBunkerConfigs = it.accountBunkerConfigs + (npub to bunker)) }
    }

    fun removeBunkerConfig(npub: String) {
        NIP46Service.sessionToClose(_config.value.accountBunkerConfigs[npub], null)?.let(NIP46Service::dropSession)
        update { it.copy(accountBunkerConfigs = it.accountBunkerConfigs - npub) }
    }

    /** Factory reset -- delete config and all data. */
    suspend fun resetApp() = withContext(Dispatchers.IO) {
        saveLock.withLock {
            val cfg = _config.value
            // First, and never written again: the inbox still in memory saved the old chats back after the wipe.
            com.nostrvault.service.DMAccountFiles.close(context.filesDir)
            configFile.delete()
            configFile.parentFile?.listFiles()
                ?.filter { it.name.startsWith(CONFIG_SET_ASIDE) }
                ?.forEach { it.delete() }
            // The key the config file used to hold goes with it.
            val pub = hexPubkey(cfg.ownerNpub) ?: cfg.ownerHexKey?.let(publicKeyOf)
            try { keyVault.forgetOwner(pub, cfg.ownerNpub) } catch (_: Exception) { }
            // "All your relay data will be lost": every added account's key, the decrypted DM caches, the notes
            // database, media, the widget snapshot and every cache go too (bug hunt 2026-11-05 #2).
            try { keyVault.forgetEverything() } catch (_: Exception) { }
            wipeAppFiles(context.filesDir)
            try { wipeOutsideFiles() } catch (_: Exception) { }
            vaulted = null
            ownerKeyFromFile = null
            secretSync = ConfigSecretSync()
            secretsInVault = emptySet()
            plaintextSecrets.clear()
            // The relay's certificate goes with its data; a new one is coming.
            LocalTls.forgetAll()
            forgetListState(context.filesDir, clearPrefs)
            _config.value = HavenConfig.newInstall()
            _activeAccountHexPubkey.value = ""
        }
    }
}

private const val CONFIG_FILE = "nostrvault_config.json"
/** How the copy of a config that could not be read is named; the time follows. */
internal const val CONFIG_SET_ASIDE = "$CONFIG_FILE.unreadable-"
private const val OWNER_KEY_FIELD = "ownerHexKey"
private val OWNER_KEY_IN_TEXT = Regex("\"$OWNER_KEY_FIELD\"\\s*:\\s*\"([0-9a-fA-F]{64})\"")

/** The hex pubkey of an npub, or of an older config's raw-hex account. */
private fun hexPubkey(npub: String): String? = when {
    npub.startsWith("npub1") -> HavenBridge.decodeNpub(npub)
    npub.length == 64 && npub.all { it in '0'..'9' || it in 'a'..'f' } -> npub
    else -> null
}

/**
 * Factory Reset: what this phone remembers about the account's published lists. [ListMerge.BASES_FILE] (what it last
 * published per list), the hashtag list cache and the keys setup made here all outlived the reset, so after signing
 * the same account back in the next media server (10063), blocked relay (10006) or hashtag (10015) edit started
 * from this phone's old copy instead of the network's, and dropped what was published since.
 */
internal fun forgetListState(filesDir: File, clearPrefs: (String) -> Unit) {
    File(filesDir, ListMerge.BASES_FILE).delete()
    clearPrefs(InterestListService.PREFS_NAME)
    clearPrefs(FreshAccountKeys.PREFS)
    // The wipe alarm's own-edit and already-notified ledgers go with the lists.
    clearPrefs(OwnListEdits.PREFS)
    clearPrefs(ListWipeWatcher.PREFS)
}

/**
 * Factory Reset: everything in the app's own files folder (config, DM caches, the relay's database and media, widget
 * snapshot, queues). The relay is stopped first by the caller. Then the reset itself writes nothing back: the app
 * relaunches into setup.
 */
internal fun wipeAppFiles(filesDir: File) {
    filesDir.listFiles()?.forEach { it.deleteRecursively() }
}

/** Whether the active account moving from [previous] to [current] is a switch. */
internal fun isAccountSwitch(previous: String, current: String): Boolean =
    previous.isNotEmpty() && previous != current

