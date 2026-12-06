package com.nostrvault.data.podcast

import com.nostrvault.data.local.CredentialStore

/**
 * Raw show secret keys (hex) in `nostrvault_credentials`, the Keystore-wrapped EncryptedSharedPreferences that holds
 * the account keys (F4 design §2b, Tron L3/S6). That file is already left out of cloud backup and device transfer by
 * `backup_rules.xml` and `data_extraction_rules.xml` (allow-lists), so no new file and no new rule.
 *
 * - Entry `show-key-<owner>:<show>` ([ShowKeyRules.storeAccount]): every call names its owner, so one account never
 *   lists, signs or backs up another's shows.
 * - A stored key is never overwritten with a different one, and nothing here deletes a key except [delete], which
 *   needs a finished export first. Removing a show from the owner's list, switching or removing accounts, and
 *   Factory Reset's [CredentialStore.wipeAll] leave these alone ([ShowKeyRules.wipedByFactoryReset], Tron S6).
 *   Start fresh keeps the old store file.
 *
 * Apple twin `ShowKeyStore.swift` (Keychain `com.havenapp.showkeys`).
 */
object ShowKeyStore {
    /** Where the entries live; [CredentialStore] in the app, a map in tests. */
    interface Backing {
        fun get(account: String): String?
        fun put(account: String, value: String): Boolean
        fun remove(account: String): Boolean
        fun accounts(): Set<String>
    }

    object Credentials : Backing {
        override fun get(account: String) = CredentialStore.getConfigSecret(account)
        override fun put(account: String, value: String) = CredentialStore.storeConfigSecret(value, account)
        override fun remove(account: String) = CredentialStore.deleteConfigSecret(account)
        override fun accounts() = CredentialStore.accountsWithPrefix(ShowKeyRules.STORE_PREFIX)
    }

    sealed class SaveResult {
        data object Saved : SaveResult()
        /** Already held, same key. */
        data object AlreadyHeld : SaveResult()
        /** A different key is held for this pubkey: refused, kept the old one. */
        data object Conflict : SaveResult()
        data object Failed : SaveResult()
    }

    fun save(secretHex: String, show: String, owner: String, store: Backing = Credentials): SaveResult {
        val account = ShowKeyRules.storeAccount(owner, show)
        val key = secretHex.lowercase()
        store.get(account)?.let { held -> return if (held == key) SaveResult.AlreadyHeld else SaveResult.Conflict }
        return if (store.put(account, key)) SaveResult.Saved else SaveResult.Failed
    }

    fun secretHex(show: String, owner: String, store: Backing = Credentials): String? =
        store.get(ShowKeyRules.storeAccount(owner, show))

    /** Hex pubkeys of [owner]'s show keys on this phone. Another account's keys stay but aren't listed. */
    fun shows(owner: String, store: Backing = Credentials): List<String> =
        store.accounts().mapNotNull { ShowKeyRules.show(fromAccount = it, owner = owner) }.distinct().sorted()

    /**
     * The only way a show key leaves this phone: an explicit step after the user exported it. Reads the export mark
     * itself ([exported], [ShowKeyState.exported] in the app), so a caller can't just say it was exported (Tron L4).
     */
    fun delete(show: String, owner: String, exported: (String, String) -> Boolean, store: Backing = Credentials): Boolean {
        if (!exported(show, owner)) return false
        return store.remove(ShowKeyRules.storeAccount(owner, show))
    }
}
