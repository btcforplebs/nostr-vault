package com.nostrvault.relay

import android.util.Log
import com.nostrvault.fips.FipsBridge
import com.nostrvault.fips.FipsIngress
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

/**
 * Dialing the mesh desktop Vaults (Desktop Vaults P6, PLANS/NV_DESKTOP_VAULTS_PLAN.md §2.2 rule 3): the first that
 * answers in Desktop Vaults order becomes MAC_RELAY_URL's local ws:// address and the publish-for-me target
 * ([RelayConfiguration.macMeshRelay]). iOS twin: `RelayProcessManager+Start.swift` (P3 #2506, F1 #2507).
 *
 * [dial] runs before a start, only when the slot itself is a mesh npub. Every other mesh Vault is dialed by
 * [afterStart] once the relay is up over wss, so a paired Mac out of reach never holds a start (Tron M1 on #2506).
 */
object MeshVaultDial {
    private const val TAG = "MeshVaultDial"
    private const val NODE_POLL_MS = 500L

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    /** One background dial at a time. */
    @Volatile private var background: Job? = null

    /** The list the last background dial found nobody on, and when: a save doesn't dial it again for a while. */
    @Volatile internal var failed: Pair<List<String>, Long>? = null

    /** Bumped each time the engine starts or stops: an address dialed before that may be dead ([engineStarted]). */
    private val engineRun = java.util.concurrent.atomic.AtomicLong(0)

    /**
     * When the last redial after an engine restart found nobody, or the engine didn't come back; null when nothing
     * is owed. [retryDropped] dials again once it is [RETRY_AFTER_SAVE_MS] old.
     */
    @Volatile internal var droppedAt: Long? = null

    /**
     * The last address dropped here. While the running relay was launched with it, the relay still sends there, and
     * the freed port may be another app's by then: [leaveDeadAddress].
     */
    @Volatile internal var deadURL: String? = null

    /** How long a save waits before dialing a list that just found nobody again. A start always dials. */
    const val RETRY_AFTER_SAVE_MS = 5 * 60_000L

    /**
     * The first of [npubs] that answers. Waits up to [RelayConfiguration.MESH_NODE_WAIT_MS] for the mesh node (the
     * app starts it on open, possibly after the relay) by dialing the first; the rest share one
     * [DesktopVaultsRules.MESH_DIAL_BUDGET_MS]. Blocks.
     */
    fun dial(
        npubs: List<String>,
        dial: (String) -> FipsIngress = FipsBridge::ingress,
        pause: (Long) -> Unit = Thread::sleep,
    ): RelayConfiguration.MacMeshRelay? {
        val first = npubs.firstOrNull() ?: return null
        var ingress = dial(first)
        var waited = 0L
        while (ingress.error == FipsBridge.ERR_NOT_RUNNING && waited < RelayConfiguration.MESH_NODE_WAIT_MS) {
            pause(NODE_POLL_MS)
            waited += NODE_POLL_MS
            ingress = dial(first)
        }
        val found = ingress.url?.let(RelayConfiguration::meshWebsocketURL)?.let { first to it }
            ?: DesktopVaultsRules.firstAnswering(npubs.drop(1), DesktopVaultsRules.MESH_DIAL_BUDGET_MS) { npub ->
                dial(npub).url?.let(RelayConfiguration::meshWebsocketURL)
            }
        if (found == null) {
            Log.w(TAG, "No mesh desktop Vault answered (${npubs.size} dialed); starting without one")
            return null
        }
        Log.i(TAG, "Desktop Vault reached over the mesh (${found.first.take(16)}…)")
        return RelayConfiguration.MacMeshRelay(found.first, found.second)
    }

    /**
     * [held] dialed again on its own inside one [DesktopVaultsRules.MESH_DIAL_BUDGET_MS], or null when it no longer
     * answers. A wss start keeps the mesh Vault the relay already had this way, so a settings restart doesn't drop it
     * and cost a second restart once [afterStart] finds it again (Tron M2 on #2513). Blocks.
     */
    fun redial(held: RelayConfiguration.MacMeshRelay, dial: (String) -> FipsIngress = FipsBridge::ingress): RelayConfiguration.MacMeshRelay? =
        DesktopVaultsRules.firstAnswering(listOf(held.npub), DesktopVaultsRules.MESH_DIAL_BUDGET_MS) { npub ->
            dial(npub).url?.let(RelayConfiguration::meshWebsocketURL)
        }?.let { RelayConfiguration.MacMeshRelay(it.first, it.second) }

    /**
     * The relay is up over wss: dial the mesh Vaults now and restart once one answers, so it moves to the mesh. The
     * restart goes straight to [RelayForegroundService.restartForSavedConfig], skipping the settings applier's gap
     * (Tron F1 on #2506: after a settings restart the dial answers within seconds and the move was lost). It can't
     * loop: it runs only while the relay holds no mesh Vault, and the start it causes takes the hand-over. Nothing
     * with FIPS off, with no mesh Vault, with no relay running or while a dial runs; for a mesh-npub slot
     * (dialed before the start) only on a save. Called after each start and each config save (Mesh turned on, a Mac paired), since a save
     * no longer dials ([RelayConfiguration.comparedInputs]).
     *
     * [latest]: the saved config when the dial ends; the hand-over is dropped when the relay stopped or the Vault
     * left the list meanwhile.
     */
    fun afterStart(
        config: HavenConfig,
        latest: () -> HavenConfig,
        fromSave: Boolean = false,
        now: () -> Long = System::currentTimeMillis,
        relayRunning: () -> Boolean = { RelayForegroundService.launchedInputs != null },
        restart: suspend () -> Boolean = { RelayForegroundService.restartForSavedConfig() },
        ingress: (String) -> FipsIngress = FipsBridge::ingress,
    ): Job? {
        val npubs = config.desktopVaultMeshNpubs
        when (DesktopVaultsRules.meshDial(config.fipsMeshEnabled, config.macRelayURLInEffect, npubs)) {
            DesktopVaultsRules.MeshDial.NONE -> return null
            // A mesh-npub slot was dialed by the start itself; a save dials it again when that found nobody (Tron M1
            // on #2513: the save no longer runs launchInputs, so a Mac that woke up later was never reached).
            DesktopVaultsRules.MeshDial.BEFORE_START -> if (!fromSave) return null
            DesktopVaultsRules.MeshDial.AFTER_START -> Unit
        }
        if (RelayConfiguration.macMeshRelay != null || !relayRunning()) return null
        // Saves come often: an unreachable list is dialed again on the next start, or after a while.
        failed?.let { (list, at) -> if (fromSave && list == npubs && now() - at < RETRY_AFTER_SAVE_MS) return null }
        synchronized(this) {
            if (background?.isActive == true) return null
            return scope.launch {
                val found = dial(npubs, ingress)
                failed = if (found == null) npubs to now() else null
                if (found == null) return@launch
                val now = latest()
                if (!relayRunning() || RelayConfiguration.macMeshRelay != null || found.npub !in now.desktopVaultMeshNpubs) return@launch
                RelayConfiguration.pendingMeshRelay = found
                // A restart still draining when the wait ends keeps the hand-over for the start it will make (Tron L1).
                if (restart()) RelayConfiguration.droppingUnusedHandOver(found)
            }.also { background = it }
        }
    }

    /**
     * The mesh engine (re)started ([com.nostrvault.fips.FipsMeshManager.start]). Its old local ports died with it, so
     * the address the relay holds is most likely dead (#2901: refused on 127.0.0.1 until the relay's next start,
     * since [afterStart] never dials while one is held). Dials the held Vault again, then the others:
     *  - the address the running relay already has: kept, no relay restart;
     *  - another one: handed over to one relay restart;
     *  - nobody: dropped, the relay restarted once without it, and dialed again later ([retryDropped], the next save,
     *    start or engine start).
     *
     * The old address stays in place while this dials (up to ~20 s), so a settings save meanwhile doesn't restart the
     * relay once without a Vault and once more with it; a send to it is refused at once and the phone sends itself.
     * Waits for a dial already running, whose answer may come from the old engine. Nothing with no address held or owed.
     */
    fun engineStarted(
        latest: () -> HavenConfig,
        now: () -> Long = System::currentTimeMillis,
        launchedURL: () -> String? = { RelayForegroundService.launchedInputs?.env?.get("MAC_RELAY_URL") },
        restart: suspend () -> Boolean = { RelayForegroundService.restartForSavedConfig() },
        ingress: (String) -> FipsIngress = FipsBridge::ingress,
    ): Job? {
        val run = engineRun.incrementAndGet()
        synchronized(this) {
            val previous = background?.takeIf { it.isActive }
            if (previous == null && RelayConfiguration.macMeshRelay == null && RelayConfiguration.pendingMeshRelay == null && droppedAt == null) return null
            return scope.launch {
                previous?.join()
                redialAfterEngineStart(run, latest, now, launchedURL, restart, ingress)
            }.also { background = it }
        }
    }

    private suspend fun redialAfterEngineStart(
        run: Long,
        latest: () -> HavenConfig,
        now: () -> Long,
        launchedURL: () -> String?,
        restart: suspend () -> Boolean,
        ingress: (String) -> FipsIngress,
    ) {
        // The engine changed again: that start's own redial, or the stop, settles it.
        if (run != engineRun.get()) return
        val held = RelayConfiguration.pendingMeshRelay ?: RelayConfiguration.macMeshRelay
        if (held == null && droppedAt == null) return
        val config = latest()
        val npubs = if (config.fipsMeshEnabled) config.desktopVaultMeshNpubs else emptyList()
        // No relay up (its next start dials), the mesh off or no mesh Vault left: nothing to dial for.
        if (launchedURL() == null || npubs.isEmpty()) {
            drop(retryAt = null)
            return
        }
        val still = held?.takeIf { it.npub in npubs }
        val found = still?.let { redial(it, ingress) } ?: dial(npubs.filterNot { it == still?.npub }, ingress)
        if (run != engineRun.get()) return
        if (found == null || found.npub !in latest().desktopVaultMeshNpubs) {
            drop(retryAt = now())
            leaveDeadAddress(launchedURL, restart)
            return
        }
        droppedAt = null
        val launched = launchedURL()
        if (launched == null || launched == found.url) {
            RelayConfiguration.pendingMeshRelay = null
            RelayConfiguration.macMeshRelay = found.takeIf { launched != null }
            deadURL = null
            return
        }
        RelayConfiguration.macMeshRelay?.let { deadURL = it.url }
        RelayConfiguration.pendingMeshRelay = found
        RelayConfiguration.macMeshRelay = null
        if (restart()) RelayConfiguration.droppingUnusedHandOver(found)
    }

    /**
     * The mesh engine stopped. Its local addresses are dead, so the held one is dropped now. [comingBack]: a restart
     * whose start failed, so the Vault is still owed a dial and the relay restarts once without the dead address;
     * false when the user turned the mesh off, whose own save restarts the relay ([RelayConfigApplier]).
     */
    fun engineStopped(
        comingBack: Boolean,
        now: () -> Long = System::currentTimeMillis,
        launchedURL: () -> String? = { RelayForegroundService.launchedInputs?.env?.get("MAC_RELAY_URL") },
        restart: suspend () -> Boolean = { RelayForegroundService.restartForSavedConfig() },
    ): Job? {
        val run = engineRun.incrementAndGet()
        val owed = RelayConfiguration.macMeshRelay != null || RelayConfiguration.pendingMeshRelay != null || droppedAt != null
        drop(retryAt = if (comingBack && owed) now() else null)
        if (!comingBack || !owed) return null
        synchronized(this) {
            val previous = background?.takeIf { it.isActive }
            return scope.launch {
                previous?.join()
                // Back meanwhile: that start's own redial settles it.
                if (run == engineRun.get()) leaveDeadAddress(launchedURL, restart)
            }.also { background = it }
        }
    }

    /**
     * Restarts the relay without a dropped address it still runs with. Once: the new start no longer has it. A wait
     * that ran out leaves [deadURL] set, so the next failed retry asks again if the relay still has it.
     */
    private suspend fun leaveDeadAddress(launchedURL: () -> String?, restart: suspend () -> Boolean) {
        val dead = deadURL ?: return
        if (launchedURL() == dead && !restart()) return
        deadURL = null
    }

    /**
     * While the engine runs (its 30 s poll): a Vault dropped by [engineStarted] is dialed again, at most every
     * [RETRY_AFTER_SAVE_MS]. Nothing when none is owed, a dial runs, or the relay found one meanwhile.
     */
    fun retryDropped(
        latest: () -> HavenConfig,
        now: () -> Long = System::currentTimeMillis,
        launchedURL: () -> String? = { RelayForegroundService.launchedInputs?.env?.get("MAC_RELAY_URL") },
        restart: suspend () -> Boolean = { RelayForegroundService.restartForSavedConfig() },
        ingress: (String) -> FipsIngress = FipsBridge::ingress,
    ): Job? {
        val since = droppedAt ?: return null
        if (now() - since < RETRY_AFTER_SAVE_MS) return null
        synchronized(this) {
            if (background?.isActive == true) return null
            if (RelayConfiguration.macMeshRelay != null) {
                droppedAt = null
                return null
            }
            val run = engineRun.get()
            return scope.launch { redialAfterEngineStart(run, latest, now, launchedURL, restart, ingress) }.also { background = it }
        }
    }

    private fun drop(retryAt: Long?) {
        RelayConfiguration.macMeshRelay?.let { deadURL = it.url }
        RelayConfiguration.pendingMeshRelay = null
        RelayConfiguration.macMeshRelay = null
        droppedAt = retryAt
    }
}
