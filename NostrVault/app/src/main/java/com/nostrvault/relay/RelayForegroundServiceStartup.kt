package com.nostrvault.relay

import android.util.Log
import com.nostrvault.relay.RelayForegroundService.Companion.HEALTH_CHECK_INTERVAL_MS
import com.nostrvault.relay.RelayForegroundService.Companion.HEALTH_CHECK_TIMEOUT_MS
import com.nostrvault.relay.RelayForegroundService.Companion.MAX_RETRY_ATTEMPTS
import com.nostrvault.relay.RelayForegroundService.Companion.RESTART_BOOT_SETTLE_TIMEOUT_MS
import com.nostrvault.relay.RelayForegroundService.Companion.RETRY_DELAYS_MS
import com.nostrvault.relay.RelayForegroundService.Companion.SHUTDOWN_TIMEOUT_MS
import com.nostrvault.relay.RelayForegroundService.Companion.TAG
import com.nostrvault.relay.RelayForegroundService.Companion._readyForConnections
import com.nostrvault.relay.RelayForegroundService.Companion._relayStatus
import com.nostrvault.relay.RelayForegroundService.Companion.launchedInputs
import com.nostrvault.relay.RelayForegroundService.LifecycleState
import com.nostrvault.relay.RelayForegroundService.RelayStatus
import java.io.File
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

    // ── Database lock clearing ─────────────────────────────────────

    /**
     * Delete stale BadgerDB LOCK files that persist after a Go crash.
     * Without this, the next start fails immediately with "Cannot acquire
     * directory lock" and the relay never comes up.
     *
     * Never while the last run is still shutting down ([RelayDrainState]):
     * those LOCK files belong to databases that are still open.
     */
    internal fun RelayForegroundService.clearDatabaseLocks(relayDataDir: File) {
        if (RelayDrainState.isDraining) {
            Log.w(TAG, "Not clearing database locks: the last relay run is still shutting down")
            return
        }
        var cleared = 0
        for (sub in RelayConfiguration.dbSubdirs) {
            for (prefix in listOf("db", "data")) {
                val lockFile = File(relayDataDir, "$prefix/$sub/LOCK")
                if (lockFile.exists()) {
                    lockFile.delete()
                    cleared++
                    Log.d(TAG, "Cleared stale lock: ${lockFile.absolutePath}")
                }
            }
        }
        if (cleared > 0) {
            Log.i(TAG, "Cleared $cleared stale database lock(s)")
        }
    }

    // ── TCP health check ───────────────────────────────────────────

    /**
     * Poll the relay's TCP port to confirm it's actually listening.
     * startRelay() returns as soon as the Go side spawns its HTTP server
     * goroutine, but that goroutine can crash moments later. This catches it.
     */
    private suspend fun RelayForegroundService.waitForRelayHealthy(port: Int): Boolean {
        val deadline = System.currentTimeMillis() + HEALTH_CHECK_TIMEOUT_MS
        var attempt = 0
        while (System.currentTimeMillis() < deadline) {
            if (isShuttingDown) return false
            attempt++
            try {
                val ours = withContext(Dispatchers.IO) { RelayIdentity.answersAsOurs(port, 1000) }
                // Something else holds the port: not ours, so not running.
                if (!ours) {
                    Log.e(TAG, "Port $port answers, but not as this app's relay (another relay app on the same port?)")
                    return false
                }
                Log.i(TAG, "Health check passed on attempt $attempt (port $port)")
                return true
            } catch (_: Exception) {
                delay(HEALTH_CHECK_INTERVAL_MS)
            }
        }
        Log.e(TAG, "Health check failed after ${HEALTH_CHECK_TIMEOUT_MS}ms ($attempt attempts)")
        return false
    }

    // ── Retry with backoff ─────────────────────────────────────────

    /**
     * Stop the Go side, wait with exponential backoff, clear locks, and retry.
     * Gives up after [MAX_RETRY_ATTEMPTS] and sets status to OFFLINE.
     */
    private suspend fun RelayForegroundService.attemptRetry(relayDataDir: File) {
        // A start refused because the last run still holds the databases is
        // not a failed start: wait for that run to let go, then start again
        // with a fresh count. Giving up here left the vault offline for good
        // seconds before the drain finished.
        when (RelayDrainState.awaitDrainedIfDraining { isShuttingDown }) {
            null -> Unit
            RelayDrainState.Wait.STOPPED -> return
            RelayDrainState.Wait.TIMED_OUT -> return leaveOfflineAfterDrainTimeout()
            RelayDrainState.Wait.DRAINED -> {
                Log.i(TAG, "Last relay run has shut down; starting again")
                lifecycleState = LifecycleState.IDLE
                retryCount = 0
                startGoRelay()
                return
            }
        }
        if (retryCount >= MAX_RETRY_ATTEMPTS || isShuttingDown) {
            Log.e(TAG, "Giving up: retries=$retryCount/$MAX_RETRY_ATTEMPTS, shuttingDown=$isShuttingDown")
            clearEngineStartCount() // it failed, but the app lived
            lifecycleState = LifecycleState.IDLE
            _relayStatus.value = RelayStatus.OFFLINE
            updateNotification(RelayStatus.OFFLINE)
            return
        }

        val delayMs = RETRY_DELAYS_MS[retryCount.coerceAtMost(RETRY_DELAYS_MS.size - 1)]
        retryCount++
        Log.w(TAG, "Retry $retryCount/$MAX_RETRY_ATTEMPTS in ${delayMs}ms")

        // Stop Go side if still alive
        try {
            if (HavenBridge.isLoaded) {
                withContext(Dispatchers.IO) {
                    withTimeoutOrNull(SHUTDOWN_TIMEOUT_MS) {
                        HavenBridge.stopRelay()
                    }
                }
            }
        } catch (e: Throwable) {
            Log.w(TAG, "Error stopping relay before retry: ${e.message}")
        }

        lifecycleState = LifecycleState.IDLE
        delay(delayMs)

        clearDatabaseLocks(relayDataDir)
        startGoRelay()
    }

    // ── Stop before a restart ──────────────────────────────────────

    /**
     * Stops the Go relay and waits until its last run has really shut down
     * (its databases closed), so a restart neither gets "already running"
     * nor opens the databases beside the old run. Returns false if the
     * service is shutting down meanwhile, or if the old run is still going
     * after [RelayDrainState.MAX_WAIT_MS] (the relay is then left offline).
     */
    internal suspend fun RelayForegroundService.stopGoRelayAndAwaitDrain(): Boolean {
        try {
            if (HavenBridge.isLoaded) {
                withContext(Dispatchers.IO) {
                    withTimeoutOrNull(SHUTDOWN_TIMEOUT_MS) { HavenBridge.stopRelay() }
                } ?: Log.w(TAG, "stopRelay() timed out before a restart")
            }
        } catch (e: Throwable) {
            Log.w(TAG, "Error stopping relay before a restart: ${e.message}")
        }
        return when (RelayDrainState.awaitDrained { isShuttingDown }) {
            RelayDrainState.Wait.DRAINED -> !isShuttingDown
            RelayDrainState.Wait.STOPPED -> false
            RelayDrainState.Wait.TIMED_OUT -> {
                leaveOfflineAfterDrainTimeout()
                false
            }
        }
    }

    /**
     * The old run never let go: leave the relay offline until the app starts
     * it again, rather than wait in STOPPING or BOOTING for good.
     */
    private fun RelayForegroundService.leaveOfflineAfterDrainTimeout() {
        Log.e(TAG, "Last relay run still shutting down after ${RelayDrainState.MAX_WAIT_MS / 1000}s; leaving the relay offline")
        lifecycleState = LifecycleState.IDLE
        _relayStatus.value = RelayStatus.OFFLINE
        updateNotification(RelayStatus.OFFLINE)
    }

    // ── Main relay start ───────────────────────────────────────────

    internal suspend fun RelayForegroundService.startGoRelay() {
        // Guard: only start from IDLE, and never while shutting down
        if (lifecycleState != LifecycleState.IDLE || isShuttingDown) {
            Log.i(TAG, "Skipping start: state=$lifecycleState, shuttingDown=$isShuttingDown")
            return
        }
        lifecycleState = LifecycleState.BOOTING

        if (!HavenBridge.isLoaded) {
            Log.e(TAG, "Cannot start relay: libhaven.so not loaded")
            lifecycleState = LifecycleState.IDLE
            _relayStatus.value = RelayStatus.OFFLINE
            stopSelf()
            return
        }

        _relayStatus.value = RelayStatus.BOOTING
        updateNotification(RelayStatus.BOOTING)
        countEngineStart()

        try {
            // Set up relay data directory
            val relayDataDir = File(filesDir, "relay_data")
            RelayConfiguration.ensureDirectories(relayDataDir)

            // Clear stale database locks before every start
            clearDatabaseLocks(relayDataDir)

            val config = loadSavedConfig()

            currentRelayPort = config.relayPort

            // Everything below is written from these inputs, the same struct
            // RelayConfigApplier compares, so a setting the relay reads here
            // can never be missed by the settings auto-restart.
            val inputs = RelayConfiguration.launchInputs(config, relayDataDir)
            launchedInputs = inputs

            // Set environment variables
            for ((key, value) in inputs.env) {
                HavenBridge.setEnv(key, value)
            }
            // Before StartRelayC(0) on first run: keep the web to the follows (haven-go firstRunEnv).
            HavenBridge.setEnv("HAVEN_FIRST_RUN", if (RelayForegroundService.firstRun) "1" else "0")
            HavenBridge.setEnv(com.nostrvault.service.ImportResult.OTHER_VAULT_ENV, RelayForegroundService.otherVaultRelay.orEmpty())

            // Fix file-based env vars: Go uses os.ReadFile with the
            // bare filename, but Android's CWD is NOT the relay data dir.
            // The lists are rewritten every boot: config is the source of truth
            // (there is no file-editing UI), and a list edited in Settings has
            // to reach the relay when the save restarts it. These used to be
            // written only when missing, so Blastr and import-seed edits never
            // reached the relay after the first boot.
            RelayConfiguration.writeRelayListFiles(config, inputs, relayDataDir)

            // Start the relay
            Log.i(TAG, "Starting Go relay on port ${config.relayPort} (attempt ${retryCount + 1})")
            withContext(Dispatchers.IO) {
                StartupMarks.markOnce("engine called")
                // An earlier service's stop still queued would tear this run down (RelayStopper).
                RelayForegroundService.awaitPendingStop()
                RelaySignInKey.push(config)
                HavenBridge.startRelay(importMode = false)
                StartupMarks.markOnce("engine returned")
            }
            // The store answers reads now; the port comes up next.
            RelayForegroundService._engineStarts.value += 1

            // Verify the relay is actually listening before declaring success
            val healthy = waitForRelayHealthy(config.relayPort)
            if (!healthy) {
                Log.e(TAG, "Relay started but health check failed")
                attemptRetry(relayDataDir)
                return
            }

            // Success
            lifecycleState = LifecycleState.RUNNING
            retryCount = 0
            _relayStatus.value = RelayStatus.RUNNING
            updateNotification(RelayStatus.RUNNING)
            Log.i(TAG, "Go relay started successfully and health check passed")
            restoreMesh()
            restoreSites()
            restoreDmListening()
            // Up over wss: dial the mesh desktop Vaults now and move to the first that answers (P6, Tron M1 on #2506).
            MeshVaultDial.afterStart(config, latest = { loadSavedConfig() })

            // Clients may connect now. The health check above already had the
            // relay answer its NIP-11 document as this app's relay, so it is
            // serving; the 500 ms "settle" wait that used to sit here only held
            // the feed back on every launch.
            _readyForConnections.value = true
            StartupMarks.markOnce("relay ready")

            // Start the health watchdog so we detect if Go dies post-startup
            startHealthWatchdog()
            settleEngineStartLater()
        } catch (e: Exception) {
            Log.e(TAG, "Failed to start relay: ${e.message}")
            lifecycleState = LifecycleState.IDLE
            attemptRetry(File(filesDir, "relay_data"))
        }
    }

    // ── Settings restart ───────────────────────────────────────────

    /**
     * Restart the Go relay in place (the service, its foreground notification
     * and wake lock stay up) when the saved config would start it differently
     * from what it is running. Waits out a boot in progress first; a relay
     * that is stopped or retrying needs nothing, as its next start reads the
     * saved config from disk.
     */
    internal suspend fun RelayForegroundService.restartRelayInPlace() {
        withTimeoutOrNull(RESTART_BOOT_SETTLE_TIMEOUT_MS) {
            while (lifecycleState == LifecycleState.BOOTING && !isShuttingDown) delay(250)
        }
        if (lifecycleState != LifecycleState.RUNNING || isShuttingDown) {
            Log.i(TAG, "Settings restart skipped: state=$lifecycleState, shuttingDown=$isShuttingDown")
            return
        }
        val relayDataDir = File(filesDir, "relay_data")
        // Compare only: no dial, and a waiting mesh hand-over stays for the start below (P6).
        val config = loadSavedConfig()
        val saved = RelayConfiguration.comparedInputs(config, relayDataDir)
        val running = launchedInputs
        if (saved == running) {
            Log.i(TAG, "Settings restart skipped: relay already runs the saved config")
            return
        }
        // Only Read, Write, DMs or Import changed (Settings > Relays): the running relay takes the new
        // lists in place, keeping its databases and local sockets open (perf review 2026-11-28 #5).
        if (running != null && RelayConfiguration.onlyListsDiffer(saved, running)) {
            RelayConfiguration.writeReloadableListFiles(config, saved, relayDataDir)
            when (val result = HavenBridge.reloadRelayLists()) {
                0, 1 -> {
                    launchedInputs = saved
                    Log.i(TAG, "Relay lists changed; relay reloaded them in place (no restart)")
                    return
                }
                else -> Log.w(TAG, "Relay list reload unavailable ($result); restarting relay instead")
            }
        }

        Log.i(TAG, "Relay settings changed; restarting relay to apply them")
        lifecycleState = LifecycleState.STOPPING
        healthWatchdogJob?.cancel()
        _readyForConnections.value = false
        _relayStatus.value = RelayStatus.BOOTING
        updateNotification(RelayStatus.BOOTING)
        // Wait for the old run to close its databases: deleting their LOCK
        // files while they are still open is what the drain check prevents.
        if (!stopGoRelayAndAwaitDrain()) return

        lifecycleState = LifecycleState.IDLE
        retryCount = 0
        clearDatabaseLocks(relayDataDir)
        startGoRelay()
    }
