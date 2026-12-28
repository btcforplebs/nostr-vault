package com.nostrvault.service

import android.util.Log
import com.nostrvault.data.local.CONFIG_SET_ASIDE
import com.nostrvault.data.local.CredentialStore
import com.nostrvault.relay.HavenBridge
import com.nostrvault.relay.HavenConfig
import com.nostrvault.service.DMService.Companion.TAG
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.locks.ReentrantReadWriteLock
import kotlin.concurrent.read
import kotlin.concurrent.write

/**
 * The messages kept on this phone for one account: what was opened, what waits for the signer, the
 * reactions and how far each relay was read. They go when the account is removed.
 */
internal object DMAccountFiles {
    private val NAME = Regex("""dm_(?:cache|pending|reactions|reads)_([0-9a-f]{64})\.json(?:\.tmp|\.unreadable-\d+)?""")

    /** The account (hex pubkey) a message file belongs to, or null when it isn't one. */
    fun accountOf(name: String): String? = NAME.matchEntire(name)?.groupValues?.get(1)

    /** Removed in this run: nothing that was still under way may write their files again. */
    private val removed = ConcurrentHashMap.newKeySet<String>()
    /** Every write of these files reads, a delete writes: no file can land behind a delete. */
    private val lock = ReentrantReadWriteLock()

    /** Runs [write] for [file], unless its account was removed. */
    fun unlessRemoved(file: File, write: () -> Unit) = lock.read {
        val account = accountOf(file.name)
        if ((account == null || account !in removed) && (file.parentFile?.path ?: "") !in closed) write()
    }

    /** Folders a full reset is emptying. */
    private val closed = ConcurrentHashMap.newKeySet<String>()

    /** Full reset: deletes every message file in [dir], and nothing writes one there again in this run. */
    fun close(dir: File) = lock.write {
        closed += dir.path
        dir.listFiles { f -> f.name.startsWith("dm_") }.orEmpty().forEach { it.delete() }
    }

    /** From here on nothing is written for [hex]. */
    fun stopWriting(hex: String) { removed += hex }

    /** [hex] is loaded: written again, but only if [config] has it, so once it was added back. */
    fun allowWriting(hex: String, config: HavenConfig) {
        if (hex in removed && isListed(hex, config)) removed -= hex
    }

    /** Whether [hex] is an account in the list, under either way of writing it. */
    fun isListed(hex: String, config: HavenConfig): Boolean = config.allAccountNpubs().any { hexOf(it.trim()) == hex }

    /** Deletes [hex]'s files. One that can't be deleted is tried again at the next start ([sweep]). */
    fun delete(dir: File, hex: String) = lock.write { deleteWhere(dir) { it == hex } }

    /**
     * Deletes the files of accounts that are no longer on this phone. [accounts] is asked while nothing
     * can be written; null when it isn't sure, and then nothing is deleted.
     */
    fun sweep(dir: File, accounts: () -> Set<String>?): Int = lock.write {
        val keep = accounts()
        if (keep.isNullOrEmpty()) 0 else deleteWhere(dir) { it !in keep }
    }

    private fun deleteWhere(dir: File, gone: (String) -> Boolean): Int =
        dir.listFiles { f -> accountOf(f.name)?.let(gone) == true }.orEmpty().count { it.delete() }

    /**
     * Every account the config names, in use or signed out, as hex. Null unless the list was read, names
     * its owner, and all of it can be told apart: then no file may be called a leftover.
     */
    fun accountsHere(config: HavenConfig): Set<String>? {
        if (config.ownerNpub.isBlank()) return null
        val named = config.allAccountNpubs() + listOfNotNull(config.activeAccountNpub) +
            config.accountSigningModes.keys + config.accountBunkerConfigs.keys + config.whitelistedNpubs.orEmpty()
        return named.map(String::trim).filter(String::isNotEmpty).map { hexOf(it) ?: return null }.toSet()
    }

    fun hexOf(account: String): String? =
        if (account.length == 64) account.takeIf { a -> a.all { it in '0'..'9' || it in 'a'..'f' } } else HavenBridge.decodeNpub(account)

    /** A key kept here for [hex] says it is still wanted, as does a key store that can't be asked. */
    fun mayHoldKey(hex: String, store: CredentialStore): Boolean =
        try { store.unreadable.value || store.getNsec(hex) != null } catch (_: Exception) { true }
}

/**
 * [hex] was removed from this phone: its messages go too. Nothing is written for it from this call on;
 * the delete runs on this service's scope, so leaving the screen doesn't stop it.
 */
internal fun DMService.forgetAccount(hex: String): Job? {
    val config = configStore.config.value
    // The same person can still be here under another name (an owner saved as raw hex).
    if (hex.length != 64 || DMAccountFiles.isListed(hex, config)) return null
    DMAccountFiles.stopWriting(hex)
    ownListTried.removeAll { it.endsWith("|$hex") }
    val dir = config.appSupportDir ?: return null
    val before = forgetting
    val lastSave = switchSaveJob
    return scope.launch(Dispatchers.IO) {
        before?.join()
        lastSave?.join()
        runCatching { DMAccountFiles.delete(File(dir), hex) }.onFailure { Log.w(TAG, "removed account's messages: ${it.message}") }
    }.also { forgetting = it }
}

/** Files of accounts removed by an older build, or by a delete that was cut off. */
internal fun DMService.sweepRemovedAccounts() {
    try {
        val dir = File(configStore.config.value.appSupportDir ?: return)
        // An account list that couldn't be read was set aside, and setup began again: it may name more accounts.
        if (dir.list().orEmpty().any { it.startsWith(CONFIG_SET_ASIDE) }) return
        val swept = DMAccountFiles.sweep(dir) {
            if (!configStore.loaded.value) return@sweep null
            val here = DMAccountFiles.accountsHere(configStore.config.value) ?: return@sweep null
            WotAccountFiles.keepOnly(dir, here)
            val holdsKey = dir.list().orEmpty().mapNotNull(DMAccountFiles::accountOf).toSet()
                .filter { it !in here && DMAccountFiles.mayHoldKey(it, credentialStore) }
            here + holdsKey + listOfNotNull(loadedCacheKey, configStore.activeAccountHexPubkey.value)
        }
        if (swept > 0) Log.i(TAG, "deleted $swept message files of removed accounts")
    } catch (e: Exception) {
        Log.w(TAG, "removed accounts' messages not looked at: ${e.message}")
    }
}
