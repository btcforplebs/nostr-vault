package com.nostrvault.ui.screens.wallet

import android.content.Context
import androidx.lifecycle.ViewModel
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.PostingAccount
import com.nostrvault.di.ApplicationScope
import com.nostrvault.service.NostrService
import com.nostrvault.service.WalletLightningAddress
import com.nostrvault.ui.screens.profile.ProfileEditGuard
import com.nostrvault.ui.screens.profile.ProfileMetadataMerge
import com.nostrvault.ui.screens.profile.ProfileMetadataPublisher
import dagger.hilt.android.lifecycle.HiltViewModel
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import javax.inject.Inject

/**
 * The wallet card's "Receive zaps in this wallet?" offer (M10): the NWC
 * link's `lud16` as your profile's lightning address. Only [use] publishes,
 * through Edit Profile's own publish (newest profile from the relays, only
 * `lud16` changed, account checks). [dismiss] is "Not now", kept per account
 * and address. Apple twin: `WalletLightningAddressOffer.swift`.
 */
@HiltViewModel
class WalletLightningAddressViewModel @Inject constructor(
    @ApplicationContext context: Context,
    private val configStore: ConfigStore,
    private val nostrService: NostrService,
    private val publisher: ProfileMetadataPublisher,
    /** Runs the publish, so leaving the wallet right after Use it does not cancel it. */
    @ApplicationScope private val appScope: CoroutineScope,
) : ViewModel() {
    private val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    val config = configStore.config
    val profiles = nostrService.profiles
    val account = configStore.activeAccountHexPubkey

    private val _dismissed = MutableStateFlow(prefs.getStringSet(KEY_DISMISSED, emptySet()).orEmpty().toSet())
    val dismissed = _dismissed.asStateFlow()

    private val _saving = MutableStateFlow(false)
    val saving = _saving.asStateFlow()

    /** The address that was just put on the profile, for the done line. */
    private val _saved = MutableStateFlow<String?>(null)
    val saved = _saved.asStateFlow()

    private val _error = MutableStateFlow<String?>(null)
    val error = _error.asStateFlow()

    fun dismiss(account: String, address: String) {
        val all = _dismissed.value + WalletLightningAddress.dismissKey(account, address)
        prefs.edit().putStringSet(KEY_DISMISSED, all).apply()
        _dismissed.value = all
    }

    /** "Use it": publishes your kind 0 with only `lud16` set to [address]. */
    fun use(account: String, address: String) {
        if (_saving.value) return
        _error.value = null
        // Taken now: a switch during the relay lookup must not sign this as the other account.
        val lock = nostrService.lockPostingAccount()
        if (!ProfileEditGuard.maySign(signer = lock.hex, editedProfile = account, formAccount = account)) {
            _error.value = PostingAccount.MESSAGE
            return
        }
        val shownBefore = nostrService.profiles.value[account]
        val existing = shownBefore ?: FeedProfile(pubkey = account)
        val initial = mapOf(ProfileMetadataMerge.LUD16 to existing.lud16.orEmpty())
        val edited = mapOf(ProfileMetadataMerge.LUD16 to address)
        _saving.value = true
        appScope.launch(Dispatchers.Main) {
            val published = try {
                publisher.publish(existing, initial, edited, lock, onRefused = {
                    appScope.launch(Dispatchers.Main) {
                        nostrService.showLocalProfile(account, shownBefore)
                        _saved.value = null
                        _error.value = WalletLightningAddress.REFUSED
                    }
                }, onSecretKey = {})
            } finally {
                _saving.value = false
            }
            if (published != null) {
                nostrService.showLocalProfile(account, published)
                _saved.value = address
            } else {
                _error.value = NOT_SENT
            }
        }
    }

    companion object {
        private const val PREFS = "wallet_lightning_address"
        /** Same rule as Apple's key nv.nwcLud16Dismissed: "<account>|<address>". */
        private const val KEY_DISMISSED = "nwcLud16Dismissed"
        const val NOT_SENT = "Not saved: your profile couldn't be read from the relays. Try again."
    }
}
