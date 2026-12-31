package com.nostrvault.service

import android.content.Context
import android.util.Log
import com.nostrvault.data.local.CONFIG_SET_ASIDE
import com.nostrvault.data.local.ConfigCopies
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.local.CredentialStore
import com.nostrvault.data.local.ProfilePageCache
import com.nostrvault.service.audio.ValueStreamService
import com.nostrvault.service.groups.GroupService
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import java.io.File
import javax.inject.Inject
import javax.inject.Singleton

/**
 * Removes an added account and everything this phone kept for it: its key, messages, unsent group messages,
 * streaming switch, log of sent zaps and opened profiles.
 *
 * What was asked is written down first ([AccountRemovals]), so a removal the app was killed in the middle of is
 * finished at the next start ([finishCutOff]). Only that note, together with an account list that no longer has the
 * account, says someone really removed it.
 */
@Singleton
class AccountRemover @Inject constructor(
    @ApplicationContext private val context: Context,
    private val configStore: ConfigStore,
    private val credentialStore: CredentialStore,
    private val groups: GroupService,
    private val stream: dagger.Lazy<ValueStreamService>,
    private val messages: dagger.Lazy<DMService>,
) {
    /** One at a time with [keepKey]: a key stored for an account added back is never the one deleted. */
    private val lock = Mutex()
    /** Replaced in tests that run on their own clock. */
    internal var disk: kotlinx.coroutines.CoroutineDispatcher = Dispatchers.IO
    private val asked by lazy { AccountRemovals(File(context.filesDir, AccountRemovals.FILE)) }
    /** Asked for in this run: [remove] finishes these itself. */
    private val now = HashSet<String>()

    /** Runs to the end even if the screen that asked is left. */
    suspend fun remove(npub: String) = withContext(NonCancellable) {
        lock.withLock { now += npub; io { asked.add(npub) } }
        configStore.removeAccount(npub)
        // On disk before its key goes: killed in between, the account is either still whole or finished later.
        // Not saved (a full disk): the file still has the account, so its key, messages and the note stay. The next
        // start finds it whole, or finishes this if a later save went through.
        if (!configStore.save()) return@withContext
        lock.withLock {
            when {
                // Added back meanwhile.
                npub !in now -> Unit
                // The same person is still here (under another name, or added back look-only): nothing of theirs goes.
                isListed(npub) -> done(npub)
                forget(npub) -> done(npub)
            }
        }
        // Its key is gone now: the vault stops taking it as its own (VaultWhitelist).
        configStore.accountKeysChanged()
    }

    /**
     * Finishes what an earlier run was killed in the middle of. Nothing is deleted unless the account list was read
     * whole and no longer has the account.
     */
    suspend fun finishCutOff() = withContext(NonCancellable) {
        lock.withLock {
            val cutOff = io { asked.all() } - now
            if (cutOff.isEmpty() || !configStore.loaded.value || credentialStore.unreadable.value) return@withLock
            if (io { context.filesDir.list().orEmpty().any { it.startsWith(CONFIG_SET_ASIDE) } }) return@withLock
            val here = DMAccountFiles.accountsHere(configStore.config.value) ?: return@withLock
            for (npub in cutOff) {
                val hex = DMAccountFiles.hexOf(npub) ?: continue
                when {
                    // Killed before the list was saved without it: it was never removed, and stays.
                    isListed(npub) -> done(npub)
                    hex in here || hex == configStore.activeAccountHexPubkey.value -> Unit
                    forget(npub) -> done(npub)
                }
            }
        }
    }

    /**
     * Called before [npub]'s key is stored again: from here on no removal of it is finished. False when that could
     * not be written down.
     */
    suspend fun keepKey(npub: String): Boolean = lock.withLock { done(npub) }

    /** Under every way of writing the same account. */
    private suspend fun done(npub: String): Boolean {
        val hex = DMAccountFiles.hexOf(npub)
        fun same(other: String) = other == npub || (hex != null && DMAccountFiles.hexOf(other) == hex)
        now.removeAll(::same)
        return io { asked.all().filter(::same).map(asked::remove).all { it } }
    }

    private fun isListed(npub: String): Boolean {
        val config = configStore.config.value
        val hex = DMAccountFiles.hexOf(npub) ?: return npub in config.allAccountNpubs()
        return DMAccountFiles.isListed(hex, config)
    }

    /** Every step can run again. False when a key could not be deleted: it is tried again at the next start. */
    private suspend fun forget(npub: String): Boolean {
        val hex = DMAccountFiles.hexOf(npub).orEmpty()
        if (hex.isEmpty()) return credentialStore.deleteCredentialHexKey(npub)
        val messagesGone = messages.get().forgetAccount(hex)
        groups.forgetAccount(hex)
        stream.get().forgetAccount(hex)
        val credentialGone = credentialStore.deleteCredentialHexKey(npub)
        val keyGone = credentialStore.deleteNsec(hex)
        val passwordGone = credentialStore.deleteKeychainPassword(npub)
        val copiesClean = io { ConfigCopies.forget(context.filesDir, npub, hex, configStore.publicKeyOf) }
        io { WotAccountFiles.forget(context.filesDir, hex) }
        io { com.nostrvault.service.groups.GroupsFeedFiles.forget(context.filesDir, hex) }
        io { SentZapLog.forget(context.filesDir, hex) }
        // The profiles it opened, kept on disk for quick reopening, go with it.
        io { ProfilePageCache.shared.forget(hex) }
        messagesGone?.join()
        return credentialGone && keyGone && passwordGone && copiesClean
    }

    private suspend fun <T> io(work: () -> T): T = withContext(disk) { work() }
}

/** The accounts someone asked to remove, by npub, until nothing of them is left. One that can't be read says nothing. */
internal class AccountRemovals(private val file: File) {
    @Synchronized fun all(): Set<String> =
        try { if (file.exists()) Json.decodeFromString<Set<String>>(file.readText()) else emptySet() } catch (_: Exception) { emptySet() }

    @Synchronized fun add(npub: String): Boolean = change { it + npub }

    @Synchronized fun remove(npub: String): Boolean = change { it - npub }

    /** True once the file says so. */
    private fun change(how: (Set<String>) -> Set<String>): Boolean {
        val before = all()
        val next = how(before)
        if (next == before) return true
        return try {
            if (next.isEmpty()) file.delete() else { DMFiles.write(file, Json.encodeToString(next)); true }
        } catch (e: Exception) {
            Log.w("AccountRemover", "removals not saved: ${e.message}")
            false
        }
    }

    companion object {
        const val FILE = "account_removals.json"
    }
}
