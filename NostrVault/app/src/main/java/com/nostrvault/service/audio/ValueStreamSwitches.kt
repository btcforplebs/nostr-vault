package com.nostrvault.service.audio

import android.content.Context
import android.content.SharedPreferences
import com.nostrvault.relay.HavenBridge
import com.nostrvault.relay.HavenConfig
import kotlinx.serialization.json.Json

/**
 * Which accounts stream sats, by lowercase hex pubkey. Each account has its own switch, off until it is turned on there;
 * the rate and the limits stay one set for the device. Pure. Apple twin `Models/Audio/ValueStreamSwitches.swift`.
 */
data class ValueStreamSwitches(val on: Map<String, Boolean> = emptyMap()) {
    fun isOn(account: String): Boolean = account.isNotEmpty() && on[account.lowercase()] == true

    fun with(account: String, value: Boolean): ValueStreamSwitches =
        if (account.isEmpty()) this else copy(on = on + (account.lowercase() to value))

    /** The account was removed: it starts off if it comes back. */
    fun without(account: String): ValueStreamSwitches = copy(on = on - account.lowercase())

    fun save(prefs: SharedPreferences) = prefs.edit().putString(KEY, json.encodeToString(on)).apply()

    companion object {
        const val PREFS = "nv_value_stream"
        const val SETTINGS_KEY = "settings"
        private const val KEY = "accounts"
        private val json = Json { ignoreUnknownKeys = true }

        /**
         * Before each account had its own there was one switch for all. Every account on the phone at the update keeps
         * what it said. Runs right after the config is read at a start, before an account can be added, so one added
         * later starts off. Does nothing once it has run.
         */
        fun convertOnce(context: Context, config: HavenConfig) =
            convertOnce(context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)) {
                // Older configs can hold an account as raw hex.
                config.allAccountNpubs().mapNotNull { if (it.startsWith("npub1")) HavenBridge.decodeNpub(it) else it.takeIf { hex -> hex.length == 64 } }
            }

        internal fun convertOnce(prefs: SharedPreferences, accounts: () -> List<String>) {
            if (prefs.contains(KEY) || !oldSwitch(prefs)) return
            ValueStreamSwitches(accounts().associate { it.lowercase() to true }).save(prefs)
        }

        /** Null while the old switch is on and not converted yet. Streaming stays off until then. */
        fun saved(prefs: SharedPreferences): ValueStreamSwitches? {
            val on = prefs.getString(KEY, null)?.let { runCatching { json.decodeFromString<Map<String, Boolean>>(it) }.getOrNull() }
            return if (on != null) ValueStreamSwitches(on) else if (oldSwitch(prefs)) null else ValueStreamSwitches()
        }

        private fun oldSwitch(prefs: SharedPreferences): Boolean = prefs.getString(SETTINGS_KEY, null)
            ?.let { runCatching { json.decodeFromString<ValueStreamLedger.Settings>(it) }.getOrNull() }?.enabled == true
    }
}
