package com.nostrvault.ui.screens.settings

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.local.CredentialStore
import com.nostrvault.fips.FipsSignerLink
import com.nostrvault.relay.AccountBunkerConfig
import com.nostrvault.relay.HavenBridge
import com.nostrvault.relay.HavenConfig
import com.nostrvault.service.BunkerSecret
import com.nostrvault.service.NIP46Service
import com.nostrvault.service.NIP49Service
import com.nostrvault.setup.IdentityInput
import com.nostrvault.setup.IdentityInputText
import com.nostrvault.setup.Nip05Lookup
import com.nostrvault.setup.identityChecksumOK
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.withContext

/**
 * Settings › Add Account: adds whatever sign-in takes ([IdentityInput]) as another account.
 *
 * Every way in keeps the same rules. The account in use stays in use, with its key and signer untouched. Everything
 * that can fail or be cancelled happens first and the account is saved in one step at the end, so a failed or
 * cancelled add leaves nothing behind. An account that is already here and can sign is never changed.
 *
 * Each call returns the message to show, or null once the account is added.
 */
internal class AccountAdder(
    private val configStore: ConfigStore,
    private val credentialStore: CredentialStore,
    private val lookUpName: suspend (String) -> Nip05Lookup.Result = Nip05Lookup::resolve,
    /** The account was added, or a look-only one got its key. */
    private val onAdded: (npub: String) -> Unit = {},
) {
    private val config: HavenConfig get() = configStore.config.value

    /** [password] only matters for an ncryptsec: the one it was locked with. */
    suspend fun add(input: IdentityInput, password: String = ""): String? {
        if (!identityChecksumOK(input)) return IdentityInputText.INCOMPLETE_KEY
        return when (input) {
            is IdentityInput.PublicKey -> addViewOnly(input.key)
            is IdentityInput.Nip05 -> when (val found = lookUpName(input.name)) {
                is Nip05Lookup.Result.Found -> addViewOnly(found.npub)
                is Nip05Lookup.Result.Failed -> IdentityInputText.nameNotFound(input.name)
            }
            is IdentityInput.SecretKey -> {
                val hex = HavenBridge.nsecToHex(input.key) ?: return IdentityInputText.INCOMPLETE_KEY
                addKey(hex)
            }
            is IdentityInput.EncryptedSecretKey -> {
                val hex = withContext(Dispatchers.IO) {
                    runCatching { NIP49Service.decrypt(input.key, password) }.getOrNull()
                } ?: return IdentityInputText.WRONG_PASSWORD
                addKey(hex)
            }
            is IdentityInput.RemoteSigner -> {
                val client = HavenBridge.generateKeyPair()?.split(":")
                if (client == null || client.size != 2) return "Could not create a client key for the signer"
                addSigner(input.uri.trim(), client[0], client[1])
            }
            IdentityInput.Empty, IdentityInput.HexKey, IdentityInput.Unrecognised -> input.hint ?: IdentityInput.Unrecognised.hint
        }
    }

    /** Finishes a nostrconnect:// pairing: stored like a pasted bunker link, with the pairing's own client key. */
    suspend fun addPaired(request: NIP46Service.NostrConnectRequest, signerPubkey: String): String? =
        addSigner(
            NIP46Service.bunkerUri(signerPubkey, request.relays),
            request.clientSecretKey,
            request.clientPubkey,
        )

    /** A public key alone: the account can be looked at, not posted from. */
    private fun addViewOnly(npub: String): String? {
        val hex = HavenBridge.decodeNpub(npub) ?: return IdentityInputText.INCOMPLETE_KEY
        if (existing(hex) != null) return ALREADY_ADDED
        save(npub, "local", bunker = null)
        return null
    }

    private suspend fun addKey(hex: String): String? {
        val pub = withContext(Dispatchers.IO) { HavenBridge.getPublicKey(hex) } ?: return "Failed to derive public key"
        val npub = HavenBridge.encodeNpub(pub) ?: return "Failed to derive public key"
        val here = existing(pub)
        if (here != null) {
            if (canSign(here, pub)) return ALREADY_ADDED
            // The Vault's own key is kept locked with a password, which Import Private Key asks for.
            if (here == config.ownerNpub) return OWNER_NEEDS_IMPORT
            // Look-only until now: this is its key.
            if (!storeKey(hex, pub, here)) return KEY_NOT_SAVED
            configStore.setSigningMode(here, "local")
            // Its key is new here: the vault takes this account as its own (VaultWhitelist).
            configStore.accountKeysChanged()
            onAdded(here)
            return null
        }
        if (!storeKey(hex, pub, npub)) return KEY_NOT_SAVED
        save(npub, "local", bunker = null)
        return null
    }

    /**
     * Logs in to the signer in the background, never as the app's live signer: the account in use may be signing
     * through its own. Switching to the new account later takes this session up (NIP46Service.connectForAccount).
     * Unless the account is added, the session is closed again.
     */
    private suspend fun addSigner(uri: String, clientSecretKey: String, clientPubkey: String): String? {
        if (FipsSignerLink.namesFips(uri)) return FipsSignerLink.NEEDS_NEWER_BUILD
        val pairing = AccountBunkerConfig(bunkerURI = uri, clientSecretKey = clientSecretKey, clientPubkey = clientPubkey)
        val signer = NIP46Service.signerKey(pairing)
        // Sessions are kept per signer. One an account here already uses is that account's: nothing is sent to it,
        // so the session closed below is only ever the one opened here.
        if (signer.isEmpty()) return IdentityInputText.SIGNER_NOT_REACHED
        if (signerInUse(signer)) return SIGNER_IN_USE
        var added = false
        try {
            val pubkey = withContext(Dispatchers.IO) {
                runCatching { NIP46Service.bridge.connectBackground(clientSecretKey, uri) }.getOrNull()
            } ?: return IdentityInputText.SIGNER_NOT_REACHED
            val npub = HavenBridge.encodeNpub(pubkey) ?: return IdentityInputText.SIGNER_NOT_REACHED
            if (existing(pubkey) != null) return ALREADY_ADDED
            // Stored without the secret this login just spent.
            save(npub, "nip46", pairing.copy(bunkerURI = BunkerSecret.withoutSecret(uri), signerPubkey = pubkey))
            added = true
            return null
        } finally {
            // Checked again: the same link, tried twice, can have been added by the other try.
            if (!added && !signerInUse(signer)) {
                withContext(NonCancellable + Dispatchers.IO) { runCatching { NIP46Service.bridge.drop(signer) } }
            }
        }
    }

    /** The one write that adds an account. Doesn't switch to it. */
    private fun save(npub: String, mode: String, bunker: AccountBunkerConfig?) {
        configStore.update { cfg ->
            cfg.copy(
                accountNpubs = if (npub in cfg.accountNpubs) cfg.accountNpubs else cfg.accountNpubs + npub,
                accountSigningModes = cfg.accountSigningModes + (npub to mode),
                accountBunkerConfigs = if (bunker == null) cfg.accountBunkerConfigs else cfg.accountBunkerConfigs + (npub to bunker),
            )
        }
        onAdded(npub)
    }

    /** Stores a key both ways it is looked up. If either write fails, what this call wrote is taken out again. */
    private fun storeKey(hex: String, pub: String, npub: String): Boolean {
        val hadCredential = credentialStore.getCredentialHexKey(npub) != null
        val hadNsec = credentialStore.getNsec(pub) != null
        val credentialStored = credentialStore.storeCredentialHexKey(hex, npub)
        val nsecStored = credentialStored && credentialStore.saveNsec(hex, pub)
        if (nsecStored) return true
        if (credentialStored && !hadCredential) credentialStore.deleteCredentialHexKey(npub)
        if (credentialStored && !hadNsec) credentialStore.deleteNsec(pub)
        return false
    }

    /** The account here with this public key, as it is stored (an older config can hold the owner as raw hex). */
    private fun existing(hex: String): String? =
        config.allAccountNpubs().firstOrNull { it == hex || HavenBridge.decodeNpub(it) == hex }

    private fun canSign(npub: String, hex: String): Boolean {
        val cfg = config
        return cfg.bunkerConfig(npub) != null || cfg.signingMode(npub) in listOf("amber", "nip46") ||
            (npub == cfg.ownerNpub && (cfg.ownerHexKey != null || cfg.ownerNcryptsec != null)) ||
            credentialStore.getCredentialHexKey(npub) != null || credentialStore.getNsec(hex) != null
    }

    private fun signerInUse(signer: String): Boolean =
        signer.equals(NIP46Service.activeSignerKey, ignoreCase = true) ||
            config.accountBunkerConfigs.values.any { NIP46Service.signerKey(it).equals(signer, ignoreCase = true) }

    companion object {
        /** The account is here already, on its own key or signer (or look-only, given only its public key again). */
        const val ALREADY_ADDED = "That account is already added."
        const val OWNER_NEEDS_IMPORT = "That account is already added. Tap it above, then Import Private Key, to post with it."
        const val SIGNER_IN_USE = "That signer is already connected to an account here."
        const val KEY_NOT_SAVED = "Couldn't save the key on this device. Try again."
    }
}

/** An nsec anywhere in the field, with a nostr: prefix or other text around it, shows on screen in full. */
internal fun addFieldShowsSecret(text: String): Boolean = text.contains("nsec1", ignoreCase = true)
