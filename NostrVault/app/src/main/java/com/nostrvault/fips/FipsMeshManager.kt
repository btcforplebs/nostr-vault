package com.nostrvault.fips

import android.util.Log
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.local.CredentialStore
import com.nostrvault.di.ApplicationScope
import com.nostrvault.relay.HavenBridge
import com.nostrvault.relay.MeshVaultDial
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import javax.inject.Inject
import javax.inject.Singleton

/**
 * Owns the mesh endpoint's lifetime and its network identity.
 *
 * The identity is the whole point of this class. [FipsBridge.start] takes an
 * nsec and the npub derived from it *is* the address other people dial, so a
 * key that is not persisted means a new address every launch and nobody can
 * reach you twice. It lives in [CredentialStore] (AndroidKeyStore-backed),
 * separate from the account keys — the mesh address should be rotatable
 * without touching the social identity.
 */
@Singleton
class FipsMeshManager @Inject constructor(
    private val credentialStore: CredentialStore,
    private val configStore: ConfigStore,
    @ApplicationScope private val appScope: CoroutineScope,
    private val otherVaultLink: OtherVaultLink,
    @dagger.hilt.android.qualifiers.ApplicationContext private val appContext: android.content.Context,
) {

    private val _status = MutableStateFlow(FipsStatus.stopped)
    val status: StateFlow<FipsStatus> = _status.asStateFlow()

    /**
     * One at a time across every mesh change: Mesh settings (on/off, a device added or removed, Advanced) and pairing.
     * A change reads the config inside it, so a queued Remove or Mesh off is never undone by one that read before it
     * (Tron, #981 and #1706).
     */
    val changeLock = kotlinx.coroutines.sync.Mutex()

    /** Last failure, for the UI. Cleared by a successful start. */
    private val _lastError = MutableStateFlow<String?>(null)
    val lastError: StateFlow<String?> = _lastError.asStateFlow()

    /**
     * Whether the user has asked for the relay to be reachable on the mesh.
     *
     * Derived from the config file rather than held separately: the config is
     * loaded after this singleton is constructed, so a copy taken at
     * construction time would read false on every launch.
     */
    val shareRelay: StateFlow<Boolean> = configStore.config
        .map { it.fipsShareRelay }
        .stateIn(appScope, SharingStarted.Eagerly, false)

    /**
     * When strangers may read this vault again (epoch ms), after today's [KioskDailyBudget] ran out; null while
     * they can. Sharing stays on meanwhile, and My Devices keep their full access (iPhone #1023).
     */
    private val _pausedUntil = MutableStateFlow<Long?>(null)
    val pausedUntil: StateFlow<Long?> = _pausedUntil.asStateFlow()

    /** Npubs allowed to reach this device, from the config file. */
    val peers: StateFlow<List<String>> = configStore.config
        .map { it.fipsPeers }
        .stateIn(appScope, SharingStarted.Eagerly, emptyList())

    /** False when this build ships no mesh library for the device's ABI. */
    val isAvailable: Boolean get() = FipsBridge.isAvailable

    /**
     * Start if the user left it on: on launch, and from the relay service, which is what brings
     * it back after a reboot. Both may ask; one start at a time, and none while it runs.
     */
    fun restoreIfEnabled(scope: CoroutineScope) {
        // The relay just started with no paired set: give it one before any mesh request, mesh on or off.
        scope.launch(Dispatchers.IO) { pushDeviceSet() }
        if (!configStore.config.value.fipsMeshEnabled || _status.value.running) return
        if (!restoring.compareAndSet(false, true)) return
        scope.launch {
            try {
                if (!FipsBridge.status().running) start(persist = false) else refresh()
            } finally {
                restoring.set(false)
            }
        }
    }

    private val restoring = java.util.concurrent.atomic.AtomicBoolean(false)

    // Both above init: its collector may run before the rest of the constructor.
    /** The allowlist the running engine started with; null before the first start. */
    @Volatile private var engineOwnDevices: List<String>? = null

    /** Whether a phone was linked when the running engine started ([MeshEnginePlan.hasLinkedPhone]). */
    @Volatile private var engineHasLinkedPhone = false

    /** The options the running engine started with; null before the first start. */
    @Volatile private var engineOptions: FipsStartOptions? = null

    /** One restart at a time: setPeers and the My Devices watch can both ask. */
    private val restartLock = kotlinx.coroutines.sync.Mutex()

    /** The relay's paired set (mesh device keys) from My Devices now: [MeshDeviceSetSync]. */
    fun pushDeviceSet() = MeshDeviceSetSync.push(configStore.config.value, _status.value.npub)

    init {
        watchBluetooth()
        // The relay's paired set first: a removed device's mesh key and copy tokens stop working at once, whatever
        // the mesh engine does next. Again once the engine knows this device's npub.
        // On IO throughout (it reads the mesh key): no hop back to the caller's dispatcher.
        appScope.launch(Dispatchers.IO) {
            kotlinx.coroutines.flow.combine(configStore.config, _status.map { it.npub }) { config, npub ->
                val own = npub ?: MeshKeySigner.npub()
                // This device's own mesh address is never a desktop Vault's (Desktop Vaults P6, §2.6).
                if (own != null) com.nostrvault.relay.OwnMeshNpub.value = own
                MeshDeviceSetSync.json(config, own)
            }
                .distinctUntilChanged()
                .collect { pushDeviceSet() }
        }
        // My Devices is the engine's allowlist and is fixed at start: a running engine restarts
        // when it changes. setPeers restarts on its own; this covers the home vault, which is
        // set from elsewhere (HomeVaultSender.setHomeVault).
        appScope.launch {
            // So does a phone becoming (or no longer being) linked, which turns the own-devices share on or off.
            configStore.config
                .map { MeshEnginePlan.ownDevices(it, _status.value.npub) to MeshEnginePlan.hasLinkedPhone(it) }
                .distinctUntilChanged()
                .collect {
                    withContext(Dispatchers.IO) {
                        restartKeepingAllowance(onlyIf = {
                            val config = configStore.config.value
                            engineOwnDevices != null && (
                                MeshEnginePlan.ownDevices(config, _status.value.npub) != engineOwnDevices ||
                                    MeshEnginePlan.hasLinkedPhone(config) != engineHasLinkedPhone
                                )
                        })
                    }
                }
        }
    }

    /**
     * Bind the endpoint, generating and persisting an identity the first time.
     *
     * [persist] is false when restoring a preference that is already stored —
     * writing it back on every launch would be a no-op with a disk write.
     */
    suspend fun start(persist: Boolean = true): Boolean = withContext(Dispatchers.IO) {
        if (!FipsBridge.isAvailable) {
            _lastError.value = "This build has no mesh library for your device."
            return@withContext false
        }

        // A read that failed is not "no key": minting then would change this
        // device's mesh address for every peer that saved it.
        val saved = try {
            credentialStore.readMeshNsec()
        } catch (e: Exception) {
            Log.w(TAG, "mesh identity unreadable: ${e.javaClass.simpleName}")
            _lastError.value = "Could not read the mesh identity."
            return@withContext false
        }
        val nsec = saved ?: FipsBridge.generateNsec()?.also {
            if (!credentialStore.storeMeshNsec(it)) {
                // Starting anyway would hand out an address that dies with the
                // process, which is worse than not starting: a peer would save
                // it and never reach us again.
                _lastError.value = "Could not save the mesh identity."
                return@withContext false
            }
        }
        if (nsec == null) {
            _lastError.value = "Could not create a mesh identity."
            return@withContext false
        }

        FipsSignerLink.yieldEngine()
        val rc = FipsBridge.start(nsec, startOptions())
        if (rc == 0) {
            // Share on: full sharing. Off: own devices still get the vault while a phone is linked (its sends must
            // arrive) or inside the copy window (the link's own My Devices restart among them).
            val config = configStore.config.value
            engineHasLinkedPhone = MeshEnginePlan.hasLinkedPhone(config)
            if (config.fipsShareRelay) offerRelay()
            else if (engineHasLinkedPhone ||
                OtherVaultCopy.open(copyShareUntil, System.currentTimeMillis())
            ) offerToOwnDevices()
            // B: the other vault's lasting address comes back with the engine it forwards through.
            otherVaultLink.restore()
            // A restart closed the local port the relay reaches the desktop Vault on: dial it again (#2901).
            MeshVaultDial.engineStarted(latest = { configStore.config.value })
        }
        if (rc != 0) {
            Log.w(TAG, "FipsBridgeStartWithIdentity failed: $rc")
            _lastError.value = "The mesh endpoint did not start (code $rc)."
            refresh()
            return@withContext false
        }

        _lastError.value = null
        if (persist) configStore.updateAsync { it.copy(fipsMeshEnabled = true) }
        refresh()
        watch()
        true
    }

    private var watchJob: kotlinx.coroutines.Job? = null

    /**
     * Poll while the node runs, wherever the user is. The serve cap is
     * enforced in the library, but only [refresh] counts today's strangers
     * budget and starts sharing again once the pause is over; left to the
     * Mesh screen's own poll, a pause would never end with the screen closed.
     */
    private fun watch() {
        // One poll at a time. Never cancel a running one: a restart from inside
        // its own refresh (the cap turning sharing off) would cancel the poll
        // mid-way and lose the message saying why.
        if (watchJob?.isActive == true) return
        watchJob = appScope.launch(Dispatchers.IO) {
            while (true) {
                kotlinx.coroutines.delay(WATCH_INTERVAL_MS)
                refresh()
                if (!_status.value.running) break
                MeshVaultDial.retryDropped(latest = { configStore.config.value })
            }
        }
    }

    /**
     * Who may reach this device, and how: My Devices only, when there are any
     * ([MeshEnginePlan]). The library used to run open to anyone, so any npub
     * that sent an offer learned this phone's public and LAN addresses.
     */
    private fun startOptions(): FipsStartOptions {
        // Strangers get only what is left of today (KioskDailyBudget): neither a restart nor an app launch
        // hands out a fresh allowance.
        val config = configStore.config.value
        val now = System.currentTimeMillis()
        val b = currentBudget().roll(now).engineStarted()
        budget = b
        sessionDay = b.day
        engineGen++
        // Today's budget was used up before this start: strangers wait for tomorrow from the first poll on.
        _pausedUntil.value = if (config.fipsShareRelay && b.spent) KioskDailyBudget.nextDay(now) else null
        val options = MeshEnginePlan.options(config, _status.value.npub, b.sessionLimit)
            .copy(ble = com.nostrvault.fips.nearby.NearbyPrefs.wantsBluetooth(appContext))
        engineOwnDevices = options.ownDevices
        engineOptions = options
        return options
    }

    /** Today's strangers budget, kept here between polls; the config holds the copy a launch resumes with. */
    @Volatile private var budget: KioskDailyBudget? = null

    /** The day the running engine's session started on, for [KioskDailyBudget.capReached]. */
    @Volatile private var sessionDay = ""

    private fun currentBudget(): KioskDailyBudget = budget ?: configStore.config.value.fipsStrangersBudget

    /** Writes the budget when it moved a step since the last write, or always with [force]. */
    private fun saveBudget(force: Boolean = false) {
        val b = budget ?: return
        val saved = configStore.config.value.fipsStrangersBudget
        if (force || budgetNeedsWrite(saved, b)) configStore.update { it.copy(fipsStrangersBudget = b) }
    }

    /** Bumped whenever the engine is replaced, so a poll of the old one is dropped. */
    @Volatile private var engineGen = 0L

    /** One reaction to a reached cap at a time; the Mesh screen polls too. */
    private val reactingToCap = java.util.concurrent.atomic.AtomicBoolean(false)

    /**
     * Restart to apply start-time settings, keeping what was already served.
     * Skipped when the engine is not running or [onlyIf], checked under the lock, says no.
     */
    private suspend fun restartKeepingAllowance(onlyIf: () -> Boolean = { true }) = restartLock.withLock {
        if (!_status.value.running || !onlyIf()) return@withLock
        restartNow()
    }

    private suspend fun restartNow() {
        engineGen++  // a refresh reading the old engine now discards its count
        if (configStore.config.value.fipsShareRelay) {
            FipsBridge.status().strangers?.tx?.let { tx -> budget = currentBudget().record(tx, System.currentTimeMillis()) }
            saveBudget(force = true)
        }
        FipsBridge.stop()
        if (!start(persist = false)) MeshVaultDial.engineStopped(comingBack = true)
    }

    /**
     * Replace the list of npubs allowed to reach this device.
     *
     * The library takes the list at start, so a running node is restarted to
     * apply it. The identity is persisted, so the address survives.
     * Only when the engine would start differently: the My Devices watch restarts for the same
     * change, so one link was two restarts, and each drops every link (Moto, 2026-11-06).
     */
    suspend fun setPeers(npubs: List<String>) = withContext(Dispatchers.IO) {
        val cleaned = npubs.map { it.trim() }.filter { it.startsWith("npub1") }.distinct()
        configStore.updateAsync { it.copy(fipsPeers = cleaned) }
        if (_status.value.running) restartKeepingAllowance(onlyIf = ::startsDifferently)
        refresh()
    }

    /**
     * The engine's BLE transport follows Bluetooth: turned on or off in quick settings, or its permission granted
     * later in system Settings (no broadcast for that, so checked again whenever the app comes to the front).
     * Each is one [applyNearby], which restarts nothing unless the BLE want changed. The nearby BleLane puts the
     * radio in or out on its own tick.
     */
    private fun watchBluetooth() {
        val recheck = { if (_status.value.running) appScope.launch { applyNearby() } }
        val receiver = object : android.content.BroadcastReceiver() {
            override fun onReceive(context: android.content.Context, intent: android.content.Intent) {
                when (intent.getIntExtra(android.bluetooth.BluetoothAdapter.EXTRA_STATE, -1)) {
                    android.bluetooth.BluetoothAdapter.STATE_ON, android.bluetooth.BluetoothAdapter.STATE_OFF -> recheck()
                }
            }
        }
        runCatching {
            androidx.core.content.ContextCompat.registerReceiver(
                appContext, receiver,
                android.content.IntentFilter(android.bluetooth.BluetoothAdapter.ACTION_STATE_CHANGED),
                androidx.core.content.ContextCompat.RECEIVER_NOT_EXPORTED,
            )
        }.onFailure { android.util.Log.w("FipsMesh", "Bluetooth watch: ${it.message}") }
        runCatching {
            android.os.Handler(android.os.Looper.getMainLooper()).post {
                androidx.lifecycle.ProcessLifecycleOwner.get().lifecycle.addObserver(object : androidx.lifecycle.DefaultLifecycleObserver {
                    override fun onStart(owner: androidx.lifecycle.LifecycleOwner) { recheck() }
                })
            }
        }
    }

    /** Find phones nearby (or its Bluetooth permission) changed: restart only if the engine's BLE transport must change. */
    suspend fun applyNearby() = withContext(Dispatchers.IO) {
        val want = com.nostrvault.fips.nearby.NearbyPrefs.wantsBluetooth(appContext)
        restartKeepingAllowance(onlyIf = { engineOptions?.ble != want })
        refresh()
    }

    /** The current config would start the engine with other options, or another linked-phone share, than it has. */
    private fun startsDifferently(): Boolean = MeshEnginePlan.restartNeeded(
        engineOptions, engineHasLinkedPhone, configStore.config.value, _status.value.npub,
    )

    /**
     * Finder relays and middle server, both read at start: a running node restarts to apply them,
     * and only then. Tapping the middle server that is already chosen restarts nothing.
     */
    suspend fun setAdvanced(relays: List<String>, middleServer: String) = withContext(Dispatchers.IO) {
        val cleaned = relays.map { it.trim() }.filter { it.isNotEmpty() }.distinct()
            // The defaults are stored as "none chosen", so a later change to them reaches this phone too.
            .takeUnless { it == FipsMeshSettings.DEFAULT_FINDER_RELAYS }.orEmpty()
        configStore.updateAsync { it.copy(fipsMesh = it.fipsMesh.copy(finderRelays = cleaned, middleServer = middleServer)) }
        if (_status.value.running) restartKeepingAllowance(onlyIf = ::startsDifferently)
        refresh()
    }

    /**
     * Offer this device's media to the mesh.
     *
     * With no devices the export is the relay's mesh door (blob reads and
     * owner-signed writes only): a mesh peer arrives from loopback, so a
     * stranger must never reach the relay itself (NIP-F1). With My Devices
     * set, they get the relay port and the engine sends everyone else to the
     * door ([MeshEnginePlan]). There is no un-export — the accept loop lives as long
     * as the endpoint does — which is why [setShareRelay] restarts the bridge
     * to withdraw rather than pretending a flag is enough.
     */
    private fun offerRelay() {
        val port = MeshEnginePlan.sharePort(configStore.config.value, engineOwnDevices.orEmpty())
        // The door, for strangers (or for everyone when the engine is open). Its AUTH is pinned
        // to this device's mesh address, so Go gets the npub first.
        HavenBridge.setMeshNpub(_status.value.npub ?: runCatching { MeshKeySigner.npub() }.getOrNull())
        HavenBridge.setMeshServing(true)
        val rc = FipsBridge.export(port)
        if (rc != 0) Log.w(TAG, "FipsBridgeExport($port) failed: $rc")
    }

    /** "Copy from my other vault", on A: until when its own devices may read the vault with Share off. */
    @Volatile private var copyShareUntil = 0L

    private var copyShareEnd: kotlinx.coroutines.Job? = null

    /**
     * A, after a link: share this vault with its own devices for [OtherVaultCopy.SHARE_WINDOW_MS] even with Share
     * off, so the device just linked can copy from it (twin of iOS `FipsMeshService.shareForCopy`, #1776). Only the
     * relay port, for own devices: strangers would get the door, and that stays shut as Share is off. Call it in the
     * [changeLock] queue, after the link is stored. True when the vault is reachable for the copy (by this or by
     * Share being on), for the "keep open" line.
     */
    suspend fun shareForCopy(): Boolean = withContext(Dispatchers.IO) {
        val running = FipsBridge.status().running
        val config = configStore.config.value
        // A linked phone already has own devices shared (exported at the engine's start): that covers the copy.
        val sharing = config.fipsShareRelay || MeshEnginePlan.sharesWithLinkedPhones(config)
        if (!OtherVaultCopy.sharesAfterLink(running, sharing)) return@withContext running
        copyShareUntil = System.currentTimeMillis() + OtherVaultCopy.SHARE_WINDOW_MS
        offerToOwnDevices()
        copyShareEnd?.cancel()
        copyShareEnd = appScope.launch(Dispatchers.IO) {
            kotlinx.coroutines.delay(OtherVaultCopy.SHARE_WINDOW_MS)
            // Withdrawing means dropping the endpoint (no un-export), unless Share was turned on meanwhile.
            changeLock.withLock {
                restartKeepingAllowance(onlyIf = {
                    val config = configStore.config.value
                    !config.fipsShareRelay && !MeshEnginePlan.sharesWithLinkedPhones(config) &&
                        !OtherVaultCopy.open(copyShareUntil, System.currentTimeMillis())
                })
            }
            refresh()
        }
        true
    }

    /** The relay port for own devices only; the door for strangers stays shut. */
    private fun offerToOwnDevices() {
        val rc = FipsBridge.export(MeshEnginePlan.sharePort(configStore.config.value, engineOwnDevices.orEmpty()))
        if (rc != 0) Log.w(TAG, "FipsBridgeExport for the copy failed: $rc")
    }

    /**
     * Turn relay sharing on or off.
     *
     * Being findable on the mesh and being reachable on it are separate
     * decisions, so this is a separate switch and it is off by default.
     */
    suspend fun setShareRelay(enabled: Boolean): Unit = withContext(Dispatchers.IO) {
        // Switching sharing does not refill today's strangers budget: that is per day (KioskDailyBudget).
        configStore.updateAsync { it.copy(fipsShareRelay = enabled) }
        if (!enabled) _pausedUntil.value = null
        if (!_status.value.running) return@withContext
        if (enabled) {
            offerRelay()
        } else {
            // Withdrawing means dropping the endpoint. The identity is
            // persisted, so the address survives the restart.
            HavenBridge.setMeshServing(false)
            FipsBridge.stop()
            if (!start(persist = false)) MeshVaultDial.engineStopped(comingBack = true)
        }
        refresh()
    }

    suspend fun stop() = withContext(Dispatchers.IO) {
        HavenBridge.setMeshServing(false)
        FipsBridge.stop()
        MeshVaultDial.engineStopped(comingBack = false)
        configStore.updateAsync { it.copy(fipsMeshEnabled = false) }
        refresh()
    }

    /** Re-read the bridge. Polled: nothing ever calls back into the JVM. */
    suspend fun refresh(): Unit = withContext(Dispatchers.IO) {
        // Count and budget must belong to the same engine: drop the poll if a restart swapped engines meanwhile
        // (Tron, #471).
        val gen = engineGen
        val status = FipsBridge.status()
        _status.value = status
        val sharing = configStore.config.value.fipsShareRelay
        if (!status.running || !sharing || gen != engineGen) return@withContext
        val now = System.currentTimeMillis()
        status.strangers?.tx?.let { tx -> budget = currentBudget().record(tx, now); saveBudget() }
        // At the limit the engine stops serving strangers by itself. Sharing stays on and starts again when the
        // budget allows: turning it off would let anyone who uses up the limit keep it off until the owner came back.
        if (!reactingToCap.compareAndSet(false, true)) return@withContext
        try {
            when (KioskDailyBudget.step(status.capReached, _pausedUntil.value, now)) {
                KioskDailyBudget.Step.NONE -> Unit
                KioskDailyBudget.Step.PAUSE -> {
                    val (b, until) = currentBudget().capReached(sessionDay, now)
                    budget = b
                    saveBudget(force = true)
                    Log.i(TAG, "sharing paused for others: today's limit reached, again at $until")
                    _pausedUntil.value = until
                }
                KioskDailyBudget.Step.RESUME -> {
                    // A new session takes its limit from the budget at start: a fresh start, not the engine's own
                    // share-again, which would keep the old session's limit.
                    Log.i(TAG, "sharing again for others: a new session")
                    _pausedUntil.value = null
                    appScope.launch(Dispatchers.IO) { changeLock.withLock { restartKeepingAllowance() } }
                }
            }
        } finally {
            reactingToCap.set(false)
        }
    }

    private companion object {
        const val TAG = "FipsMeshManager"
        // A limit that takes a gigabyte to reach needs no faster check.
        const val WATCH_INTERVAL_MS = 30_000L
    }
}

/** Budget writes are batched to this much new traffic, so the Mesh screen's 2 s poll does not write the file each time. */
internal const val BUDGET_PERSIST_STEP = 16L shl 20

/** Whether [now] differs enough from the [saved] copy to write it: a new day, or a step more used. */
internal fun budgetNeedsWrite(saved: KioskDailyBudget, now: KioskDailyBudget): Boolean =
    saved.day != now.day || now.usedBytes - saved.usedBytes >= BUDGET_PERSIST_STEP || (now.spent && !saved.spent)
