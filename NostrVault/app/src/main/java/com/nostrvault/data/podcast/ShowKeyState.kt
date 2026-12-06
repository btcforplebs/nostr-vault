package com.nostrvault.data.podcast

import android.content.Context
import android.content.SharedPreferences
import kotlinx.serialization.json.Json

/**
 * What this phone knows about each show key besides the key itself, in a plain prefs file (`nv_show_keys`, left out
 * of cloud backup by the allow-list rules): the publish log ([ShowPublishLog]), when this account got the key (the
 * theft alarm ignores older events), whether the backup was read back from another device's Vault, and whether the
 * key was exported. None of it is secret. Apple twin: `ShowPublishLogStore`, `ShowKeySafetyStore`,
 * `ShowKeyExport.exported` (UserDefaults).
 *
 * Factory Reset leaves this file, as it leaves the show keys themselves (Tron S6), so the two stay in step. Clearing
 * app data clears both.
 */
class ShowKeyState(private val prefs: SharedPreferences) {
    constructor(context: Context) : this(context.applicationContext.getSharedPreferences(FILE, Context.MODE_PRIVATE))

    private val json = Json { ignoreUnknownKeys = true }

    fun log(show: String): ShowPublishLog =
        prefs.getString(logKey(show), null)?.let { runCatching { json.decodeFromString(ShowPublishLog.serializer(), it) }.getOrNull() }
            ?: ShowPublishLog()

    @Synchronized
    fun recordSigned(show: String, id: String) = saveLog(show, log(show).adding(id))

    @Synchronized
    fun merge(show: String, other: ShowPublishLog) = saveLog(show, log(show).merging(other))

    private fun saveLog(show: String, log: ShowPublishLog) {
        prefs.edit().putString(logKey(show), json.encodeToString(ShowPublishLog.serializer(), log)).apply()
    }

    /** First time wins: a restore on a new phone keeps the original date. */
    @Synchronized
    fun markOwned(show: String, at: Long) {
        val old = ownedSince(show)
        if (old == null || at < old) prefs.edit().putLong(ownedKey(show), at).apply()
    }

    fun ownedSince(show: String): Long? = ownedKey(show).let { if (prefs.contains(it)) prefs.getLong(it, 0) else null }

    /** The key is known to exist off this phone (Tron M2): a read-back from another device's Vault, or an export. */
    fun isSafe(show: String, owner: String): Boolean =
        prefs.getBoolean(readBackKey(owner, show), false) || exported(show, owner)

    /** Kept after a read-back; one is enough, a later failed read-back doesn't take it away (the copy still exists). */
    fun record(safety: ShowKeyRules.Safety, show: String, owner: String) {
        if (safety.readBackFrom.isNotEmpty()) prefs.edit().putBoolean(readBackKey(owner, show), true).apply()
    }

    fun exported(show: String, owner: String): Boolean = prefs.getBoolean(exportedKey(owner, show), false)

    /** Called once the user copied or saved the ncryptsec. */
    fun markExported(show: String, owner: String) {
        prefs.edit().putBoolean(exportedKey(owner, show), true).apply()
    }

    private fun logKey(show: String) = "log.${show.lowercase()}"
    private fun ownedKey(show: String) = "ownedSince.${show.lowercase()}"
    private fun readBackKey(owner: String, show: String) = "readBack." + ShowKeyRules.storeAccount(owner, show)
    private fun exportedKey(owner: String, show: String) = "exported." + ShowKeyRules.storeAccount(owner, show)

    companion object {
        const val FILE = "nv_show_keys"
    }
}
