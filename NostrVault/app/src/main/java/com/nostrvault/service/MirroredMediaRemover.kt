package com.nostrvault.service

import android.util.Log
import com.nostrvault.data.local.ConfigStore
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import javax.inject.Inject
import javax.inject.Singleton

/**
 * Turning Auto-Mirror off offers to free this phone (Logen 2027-01-02): the
 * files Auto-Mirror saved ([AutoMirrorSaved]) go, nothing the owner uploaded
 * or saved by hand. Each file goes through "Delete from this device"
 * ([deleteFromThisDevice]): an outside server must prove it holds the file
 * right now, or it stays. Nothing is deleted from a server or another device.
 * iOS twin: Tidy's, same wording.
 */
@Singleton
class MirroredMediaRemover @Inject constructor(
    internal val blossom: BlossomService,
    private val configStore: ConfigStore,
) {
    /** What Auto-Mirror saved that is still on this phone. */
    data class OnPhone(val files: Int, val bytes: Long)

    data class Run(
        val running: Boolean = false,
        val done: Int = 0,
        val total: Int = 0,
        val removed: Int = 0,
        val freedBytes: Long = 0,
        /** Kept: no server proved a copy right now, or the file couldn't be removed. */
        val kept: Int = 0,
        /** Stopped early because Auto-Mirror was turned back on. */
        val stopped: Boolean = false,
        val finished: Boolean = false,
    )

    private val _run = MutableStateFlow(Run())
    val run: StateFlow<Run> = _run.asStateFlow()

    /** Sizes every listed file still here; listed files already gone come off the list. */
    suspend fun onPhone(): OnPhone = withContext(Dispatchers.IO) {
        // A file a quit left aside mid-check goes back in the vault first, whatever the switch says (#4553 M2).
        blossom.restoreDeleteHereAside()
        var files = 0
        var bytes = 0L
        for (hash in blossom.mirroredHere.all()) {
            val copies = blossom.vaultFiles(hash)
            if (copies.isEmpty()) {
                blossom.mirroredHere.forget(hash)
                continue
            }
            files++
            bytes += copies.sumOf { it.length() }
        }
        OnPhone(files, bytes)
    }

    /** Starts removing; false when a removal already runs. */
    fun start(): Boolean {
        synchronized(_run) {
            if (_run.value.running) return false
            _run.value = Run(running = true)
        }
        blossom.scope.launch { removeAll() }
        return true
    }

    /** Clears a finished run's result once shown. */
    fun dismiss() {
        synchronized(_run) { if (!_run.value.running) _run.value = Run() }
    }

    internal suspend fun removeAll() {
        val hashes = blossom.mirroredHere.all()
        var state = Run(running = true, total = hashes.size)
        _run.value = state
        for (hash in hashes) {
            // Turned back on meanwhile: the rest stay.
            if (configStore.config.value.autoMirrorMedia) {
                state = state.copy(stopped = true)
                break
            }
            // Saved by hand since the list was read: not ours to remove.
            if (!blossom.mirroredHere.contains(hash)) {
                state = state.copy(done = state.done + 1)
                _run.value = state
                continue
            }
            // Asked again after the servers answer: a hand save meanwhile keeps the file (Tron, #4553 M1).
            val result = runCatching { blossom.deleteFromThisDevice(hash) { blossom.mirroredHere.contains(hash) } }
                .onFailure { Log.w(TAG, "Remove ${hash.take(8)}: ${it.message}") }
                .getOrElse { DeleteHereResult.Kept(it.message ?: "failed") }
            state = when (result) {
                is DeleteHereResult.Removed -> {
                    blossom.mirroredHere.forget(hash)
                    state.copy(removed = state.removed + 1, freedBytes = state.freedBytes + result.freedBytes)
                }
                DeleteHereResult.NotHere -> {
                    blossom.mirroredHere.forget(hash)
                    state
                }
                is DeleteHereResult.Kept ->
                    if (result.reason == DELETE_HERE_SAVED_BY_HAND) state else state.copy(kept = state.kept + 1)
            }.let { it.copy(done = it.done + 1) }
            _run.value = state
        }
        _run.value = state.copy(running = false, finished = true)
        Log.i(TAG, "Removed ${state.removed} mirrored file(s), ${state.freedBytes} bytes; kept ${state.kept}")
    }

    private companion object {
        const val TAG = "MirroredMediaRemover"
    }
}

/** "2.1 GB", "340 MB", "12 KB": decimal units, like Android's storage settings. */
internal fun mirrorFreeSize(bytes: Long): String {
    val units = listOf("KB" to 1e3, "MB" to 1e6, "GB" to 1e9, "TB" to 1e12)
    if (bytes < 1000) return "$bytes bytes"
    val (unit, size) = units.last { bytes >= it.second }
    val value = bytes / size
    return if (value >= 10 || unit == "KB") "${value.toLong()} $unit" else String.format(java.util.Locale.US, "%.1f %s", value, unit)
}

/** The question asked on switch-off. */
internal fun mirrorFreeQuestion(bytes: Long) = "Remove ${mirrorFreeSize(bytes)} of mirrored media from this phone?"

/** The line after a removal. */
internal fun mirrorFreeResult(run: MirroredMediaRemover.Run): String {
    val freed = "Freed ${mirrorFreeSize(run.freedBytes)} (${run.removed} file${if (run.removed == 1) "" else "s"})."
    val kept = if (run.kept > 0) " Kept ${run.kept}: no other copy could be confirmed right now." else ""
    val stopped = if (run.stopped) " Stopped: Auto-Mirror is on again." else ""
    return freed + kept + stopped
}
