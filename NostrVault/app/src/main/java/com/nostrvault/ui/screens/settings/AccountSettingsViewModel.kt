package com.nostrvault.ui.screens.settings

import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.local.CredentialStore
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.relay.HavenBridge
import com.nostrvault.relay.HavenConfig
import com.nostrvault.service.NIP46Service
import com.nostrvault.service.NIP49Service
import com.nostrvault.service.forgetAccount
import com.nostrvault.setup.IdentityInput
import com.nostrvault.service.NostrService
import com.nostrvault.ui.theme.*
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.async
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.Dispatchers
import javax.inject.Inject

@HiltViewModel
class AccountSettingsViewModel @Inject constructor(
    private val configStore: ConfigStore,
    private val credentialStore: CredentialStore,
    private val nostrService: NostrService,
    private val groups: com.nostrvault.service.groups.GroupService,
    private val stream: dagger.Lazy<com.nostrvault.service.audio.ValueStreamService>,
    private val messages: dagger.Lazy<com.nostrvault.service.DMService>,
) : ViewModel() {
    val config: StateFlow<HavenConfig> = configStore.config
    val profiles: StateFlow<Map<String, FeedProfile>> = nostrService.profiles
    val nip46Connected: StateFlow<Boolean> = NIP46Service.isConnected

    fun hexFor(npub: String): String = HavenBridge.decodeNpub(npub) ?: ""
    fun profileFor(npub: String): FeedProfile? = profiles.value[hexFor(npub)]

    fun ensureProfiles(npubs: List<String>) {
        val hexes = npubs.mapNotNull { HavenBridge.decodeNpub(it) }
        if (hexes.isNotEmpty()) nostrService.fetchMissingProfiles(hexes)
    }

    fun hasLocalKey(npub: String, cfg: HavenConfig): Boolean {
        if (npub == cfg.ownerNpub) {
            return cfg.ownerHexKey != null || cfg.ownerNcryptsec != null ||
                (hexFor(npub).isNotEmpty() && credentialStore.getNsec(hexFor(npub)) != null)
        }
        return credentialStore.getCredentialHexKey(npub) != null ||
            (hexFor(npub).isNotEmpty() && credentialStore.getNsec(hexFor(npub)) != null)
    }

    fun switchTo(npub: String) = viewModelScope.launch { configStore.switchActiveAccount(npub) }

    private val adder = AccountAdder(configStore, credentialStore, onAdded = ::accountAdded)

    private fun accountAdded(npub: String) {
        ensureProfiles(listOf(npub))
        _keysChanged.value++
    }

    /**
     * Adds what was typed, pasted or scanned into Add Account ([AccountAdder]). Runs in the caller's scope:
     * cancelled there, nothing is added. Returns the message to show, or null once added.
     */
    suspend fun addAccount(input: IdentityInput, password: String): String? = adder.add(input, password)

    /** Add Account's nostrconnect:// pairing; the same rules as [addAccount]. */
    suspend fun pairNostrConnect(request: NIP46Service.NostrConnectRequest, signerPubkey: String): String? =
        adder.addPaired(request, signerPubkey)

    /**
     * Gives an account that has no key on this device its private key, as
     * iOS "Import Private Key" does. [key] is an nsec (locked with a new
     * [password], typed twice) or an ncryptsec ([password] unlocks it). The
     * Vault's own account keeps it NIP-49 encrypted with the password in the
     * keystore, the way setup stores it; other accounts go into the keystore
     * the way Add Account stores them. Returns an error message, or null.
     */
    suspend fun importKeyFor(npub: String, key: String, password: String, confirm: String): String? {
        val input = IdentityInput.parse(key)
        val isOwner = npub == config.value.ownerNpub
        importKeyProblem(input, password, confirm, newPassword = isOwner)?.let { return it }
        val skHex = when (input) {
            is IdentityInput.SecretKey -> HavenBridge.decodeNsec(input.key)
                ?: return "That key doesn't look complete."
            is IdentityInput.EncryptedSecretKey -> withContext(Dispatchers.IO) {
                runCatching { NIP49Service.decrypt(input.key, password) }.getOrNull()
            } ?: return "That password didn't unlock the key."
            else -> return "Paste an nsec1… or ncryptsec1… key."
        }
        val pkHex = HavenBridge.getPublicKey(skHex) ?: return "Failed to derive public key"
        if (pkHex != hexFor(npub)) return "That key belongs to a different account."
        if (isOwner) {
            val encrypted = (input as? IdentityInput.EncryptedSecretKey)?.key
                ?: withContext(Dispatchers.IO) { runCatching { NIP49Service.encrypt(skHex, password) }.getOrNull() }
                ?: return "Failed to import and encrypt key"
            configStore.update { it.copy(ownerHexKey = skHex, ownerNcryptsec = encrypted) }
            credentialStore.storeKeychainPassword(password = password, npub = npub)
        } else {
            credentialStore.storeCredentialHexKey(skHex, npub)
        }
        credentialStore.saveNsec(skHex, pkHex)
        // A browse-only Vault (setup given just an npub) can post from now on.
        if (config.value.signingMode(npub) == "browse") {
            configStore.update { if (isOwner) it.copy(signingMode = "local", setupMode = "full") else it }
            configStore.setSigningMode(npub, "local")
        }
        // A key here now: the vault takes this account as its own (VaultWhitelist).
        configStore.accountKeysChanged()
        _keysChanged.value++
        return null
    }

    /**
     * Connects a pasted bunker link to [npub], an account already here (iOS
     * ConnectSignerSheetView.connectBunker). The signer must answer as this
     * account's key. Returns the message to show, or null once stored. Runs
     * in the view model's scope so closing the sheet mid-connect doesn't cut
     * the save in half.
     */
    suspend fun connectSignerFor(npub: String, bunkerUri: String): String? =
        viewModelScope.async {
            val parts = HavenBridge.generateKeyPair()?.split(":")
            if (parts == null || parts.size != 2) return@async SignerPairing.NOT_REACHED
            SignerPairing.pair(npub, bunkerUri.trim(), parts[0], parts[1], configStore.activeAccountHexPubkey.value, pairingStore)
        }.await()

    /**
     * Finishes a nostrconnect:// pairing for [npub], an account already here
     * (iOS ConnectSignerSheetView.pairWithClave): stored like a pasted bunker
     * link, with the pairing's own client key. Returns the message to show,
     * or null once stored.
     */
    suspend fun pairNostrConnectFor(npub: String, request: NIP46Service.NostrConnectRequest, signerPubkey: String): String? =
        viewModelScope.async {
            SignerPairing.pair(
                npub,
                NIP46Service.bunkerUri(signerPubkey, request.relays),
                request.clientSecretKey,
                request.clientPubkey,
                configStore.activeAccountHexPubkey.value,
                pairingStore,
            )
        }.await()

    private val pairingStore = SignerPairing.Store(configStore::setBunkerConfig, configStore::setSigningMode)

    /** Bumped when a key is removed: [hasLocalKey] reads the credential store, not config. */
    private val _keysChanged = kotlinx.coroutines.flow.MutableStateFlow(0)
    val keysChanged: StateFlow<Int> = _keysChanged

    /**
     * Deletes the private key stored on this device for [npub], as iOS
     * "Remove Local Key" does. With a remote signer, signing falls back to it;
     * without one nothing here can sign for the account (browse-only).
     */
    fun removeLocalKey(npub: String) {
        val cfg = config.value
        val hex = hexFor(npub)
        if (npub == cfg.ownerNpub) {
            configStore.update { it.copy(ownerHexKey = null, ownerNcryptsec = null) }
            credentialStore.deleteKeychainPassword(npub)
        } else {
            credentialStore.deleteCredentialHexKey(npub)
        }
        if (hex.isNotEmpty()) credentialStore.deleteNsec(hex)
        if (cfg.signingMode(npub) == "local" && cfg.bunkerConfig(npub) != null) {
            configStore.setSigningMode(npub, "nip46")
        }
        // No key or signer left: the vault drops it at the restart this asks for (VaultWhitelist).
        configStore.accountKeysChanged()
        _keysChanged.value++
    }

    fun disconnectSigner(npub: String) {
        // Closes this account's signer session (and detaches it if active),
        // not whichever account's session happens to be active.
        configStore.removeBunkerConfig(npub)
        configStore.setSigningMode(npub, "local")
    }

    fun setSigningMode(npub: String, mode: String) = configStore.setSigningMode(npub, mode)

    /** Removes the account and, as the confirm says and iOS does, the key stored for it. Its messages go with it. */
    fun removeAccount(npub: String) = viewModelScope.launch {
        if (npub == config.value.ownerNpub) return@launch
        val hex = hexFor(npub)
        configStore.removeAccount(npub)
        // First, and not on this screen's scope: its messages go even if the screen is left now.
        val messagesGone = if (hex.isNotEmpty()) messages.get().forgetAccount(hex) else null
        groups.forgetAccount(hex)
        if (hex.isNotEmpty()) stream.get().forgetAccount(hex)
        credentialStore.deleteCredentialHexKey(npub)
        if (hex.isNotEmpty()) credentialStore.deleteNsec(hex)
        // The profiles it opened, kept on disk for quick reopening, go with it.
        if (hex.isNotEmpty()) withContext(Dispatchers.IO) { com.nostrvault.data.local.ProfilePageCache.shared.forget(hex) }
        configStore.accountKeysChanged()
        messagesGone?.join()
        _keysChanged.value++
    }


    /** Resolve the nsec for an account (call only after biometric auth). */
    fun revealNsec(npub: String): String? {
        val cfg = config.value
        val hexKey = if (npub == cfg.ownerNpub) {
            cfg.ownerHexKey
                ?: cfg.ownerNcryptsec?.let { nc ->
                    val pw = credentialStore.getKeychainPassword(npub) ?: return@let null
                    com.nostrvault.service.NIP49Service.decrypt(nc, pw)
                }
                ?: hexFor(npub).takeIf { it.isNotEmpty() }?.let { credentialStore.getNsec(it) }
        } else {
            credentialStore.getCredentialHexKey(npub)
                ?: hexFor(npub).takeIf { it.isNotEmpty() }?.let { credentialStore.getNsec(it) }
        } ?: return null
        return HavenBridge.encodeNsec(hexKey)
    }
}

/**
 * Import Private Key's password rules, same as setup's "I already use Nostr":
 * an nsec gets a new password (8 characters, typed twice) when [newPassword]
 * (the Vault's own account, which is kept NIP-49 encrypted); an ncryptsec's
 * password already exists and only has to unlock it.
 */
internal fun importKeyProblem(
    input: IdentityInput,
    password: String,
    confirm: String,
    newPassword: Boolean,
): String? = when (input) {
    is IdentityInput.SecretKey -> when {
        !newPassword -> null
        password.length < 8 -> "Password must be at least 8 characters"
        password != confirm -> "Passwords do not match"
        else -> null
    }
    is IdentityInput.EncryptedSecretKey -> if (password.isEmpty()) "Enter the password for this key" else null
    else -> "Paste an nsec1… or ncryptsec1… key."
}
