package com.nostrvault.service.calls

import android.content.Context
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import javax.inject.Inject
import javax.inject.Singleton

/**
 * The two call numbers Logen made settings (26ee9eed): how long a call rings and how old a call
 * signal may be before it is ignored. NIP-AC's defaults: ring 60 s, stale 20 s. [fipsPathEnabled]
 * stays false until the engine's call grants (F1) and UDP door (F2) land; until then every call uses
 * the STUN-only path.
 */
data class CallSettings(
    val ringSeconds: Int = DEFAULT_RING_S,
    val staleSeconds: Int = DEFAULT_STALE_S,
    val fipsPathEnabled: Boolean = false,
) {
    companion object {
        const val DEFAULT_RING_S = 60
        const val DEFAULT_STALE_S = 20
        val RING_RANGE = 15..120
        val STALE_RANGE = 10..60

        /** How long `connecting` may last before the call ends with "couldn't connect directly". */
        const val CONNECT_TIMEOUT_MS = 20_000L

        /** How long an ended call shows its reason before going back to idle (NIP-AC S6). */
        const val ENDED_SHOW_MS = 2_000L
    }
}

/**
 * Where [CallSettings] are kept: this device's own preferences, not the synced config (they are a
 * per-phone choice, like ringtone volume).
 */
@Singleton
class CallSettingsStore @Inject constructor(@ApplicationContext context: Context) {
    private val prefs = context.getSharedPreferences("calls", Context.MODE_PRIVATE)
    private val _settings = MutableStateFlow(read())
    val settings: StateFlow<CallSettings> = _settings.asStateFlow()

    fun setRingSeconds(s: Int) {
        prefs.edit().putInt(KEY_RING, s.coerceIn(CallSettings.RING_RANGE)).apply()
        _settings.value = read()
    }

    fun setStaleSeconds(s: Int) {
        prefs.edit().putInt(KEY_STALE, s.coerceIn(CallSettings.STALE_RANGE)).apply()
        _settings.value = read()
    }

    private fun read() = CallSettings(
        ringSeconds = prefs.getInt(KEY_RING, CallSettings.DEFAULT_RING_S).coerceIn(CallSettings.RING_RANGE),
        staleSeconds = prefs.getInt(KEY_STALE, CallSettings.DEFAULT_STALE_S).coerceIn(CallSettings.STALE_RANGE),
    )

    private companion object {
        const val KEY_RING = "ring_seconds"
        const val KEY_STALE = "stale_seconds"
    }
}
