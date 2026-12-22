package com.nostrvault.ui.screens

import com.nostrvault.relay.AccountBunkerConfig
import com.nostrvault.service.NIP46Service

    /**
     * Saves the signer sign-in just connected for [npub], and lets go of the one it connected before. One that was
     * saved before this run of setup is not this run's to remove later.
     */
    internal fun SetupWizardViewModel.saveWizardSigner(npub: String, bunker: AccountBunkerConfig) {
        forgetWizardSigner(except = npub, connected = bunker)
        val savedBefore = configStore.config.value.accountBunkerConfigs[npub] != null
        if (!savedBefore) wizardSignerNpub = npub
        configStore.setBunkerConfig(npub, bunker)
    }

    /**
     * Removes the signer this run of setup connected and closes its session: the person went Back and is now someone
     * else, and no screen lists the old account. Stays for [except] (the new owner's own signer) and for an added
     * account. If that person is still the owner, setup has no owner until the new one is set. [connected] is the
     * signer live now: on the same signer, the session is the new one's and stays open.
     */
    internal fun SetupWizardViewModel.forgetWizardSigner(except: String?, connected: AccountBunkerConfig? = null) {
        val npub = wizardSignerNpub ?: return
        if (npub == except) return
        wizardSignerNpub = null
        val cfg = configStore.config.value
        val old = cfg.accountBunkerConfigs[npub] ?: return
        if (npub in cfg.accountNpubs) return
        val wasOwner = cfg.ownerNpub == npub
        val sessionIsTheNewOnes = connected != null && NIP46Service.signerKey(connected) == NIP46Service.signerKey(old)
        // The owner goes first, so setup is never this account without its signer.
        configStore.update {
            val without = it.copy(
                accountSigningModes = it.accountSigningModes - npub,
                accountBunkerConfigs = if (sessionIsTheNewOnes) it.accountBunkerConfigs - npub else it.accountBunkerConfigs,
            )
            if (wasOwner) without.copy(ownerNpub = "", signingMode = "local") else without
        }
        // With no owner named, the store keeps the active account it had.
        if (wasOwner) configStore.setActiveAccount("")
        if (!sessionIsTheNewOnes) configStore.removeBunkerConfig(npub)
    }
