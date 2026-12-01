package com.nostrvault.service.calls

import android.util.Log
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.service.FeedService
import com.nostrvault.service.NostrService
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import javax.inject.Inject
import javax.inject.Singleton

/**
 * The app's one way into calls: starts listening ([CallSignaling]), keeps one [CallSession] for the
 * active account (an account switch hangs up and releases), and exposes the current [state] for the
 * call screens.
 */
@Singleton
class CallController @Inject constructor(
    private val configStore: ConfigStore,
    private val nostrService: NostrService,
    private val signaling: CallSignaling,
    private val settingsStore: CallSettingsStore,
    private val feedService: dagger.Lazy<FeedService>,
    private val alerts: AndroidCallAlerts,
    /** The WebRTC side, also read by the call screens (video, mute, speaker). */
    val media: CallMedia,
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val lock = Mutex()
    private var session: CallSession? = null
    private val _state = MutableStateFlow<CallState>(CallState.Idle)
    val state: StateFlow<CallState> = _state.asStateFlow()

    private var stateJob: kotlinx.coroutines.Job? = null

    private var started = false

    fun start() {
        if (started) return
        started = true
        scope.launch { settingsStore.settings.collect { signaling.staleSeconds = it.staleSeconds } }
        signaling.start()
        scope.launch {
            configStore.activeAccountHexPubkey.collectLatest { switchTo(nostrService.activeHexPubkey) }
        }
        scope.launch {
            signaling.signals.collect { sig ->
                val s = lock.withLock { session }?.takeIf { it.self in sig.recipients || it.self == sig.sender } ?: return@collect
                s.onSignal(sig)
                // Look up the caller's relays while it rings (never for a stranger), so the answer isn't held up by it.
                val now = s.state.value
                if (now is CallState.Incoming && now.peer == sig.sender) signaling.warmUp(sig.sender)
            }
        }
    }

    private suspend fun switchTo(account: String) {
        val old = lock.withLock { session.also { session = null } }
        old?.close()
        stateJob?.cancel()
        _state.value = CallState.Idle
        if (account.isEmpty()) return
        val s = CallSession(
            self = account,
            scope = scope,
            settings = { settingsStore.settings.value },
            sender = { send, user -> signaling.send(send, user) },
            media = media,
            alerts = alerts,
            follows = { feedService.get().followedPubkeys.value.toSet() },
            blocked = { feedService.get().blockedHexForActiveAccount() },
        )
        lock.withLock { session = s }
        Log.d(TAG, "calls ready for ${account.take(8)}")
        stateJob = scope.launch { s.state.collect { _state.value = it } }
    }

    /** Starts a call. Null when it started, else why not. */
    suspend fun call(peer: String, type: CallType): String? {
        val s = lock.withLock { session } ?: return "Calls need an account with a key on this device."
        signaling.warmUp(peer)
        return s.call(peer, type)
    }

    suspend fun accept() { lock.withLock { session }?.accept() }
    suspend fun reject() { lock.withLock { session }?.reject() }
    suspend fun hangup() { lock.withLock { session }?.hangup() }

    private companion object {
        const val TAG = "Calls"
    }
}
