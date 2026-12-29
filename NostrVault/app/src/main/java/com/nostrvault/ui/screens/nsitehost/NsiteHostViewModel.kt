package com.nostrvault.ui.screens.nsitehost

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.service.NostrService
import com.nostrvault.service.nsitehost.NsiteHost
import com.nostrvault.service.nsitehost.NsiteHostLogic
import com.nostrvault.service.nsitehost.NsiteNode
import dagger.hilt.android.lifecycle.HiltViewModel
import javax.inject.Inject
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn

@HiltViewModel
class NsiteHostViewModel @Inject constructor(
    private val host: NsiteHost,
    private val nostr: NostrService,
    config: ConfigStore,
) : ViewModel() {
    /** What the page needs to know of the active account and its Vault. */
    data class Account(val hex: String = "", val remoteSigner: Boolean = false, val ownRelay: Boolean = true)

    val view = host.view
    val states = host.states
    val account = config.config
        .map { Triple(it.activeOrOwnerNpub(), it.activeSigningMode(), it.useExternalRelay) }
        .distinctUntilChanged()
        .map { (npub, mode, external) -> Account(nostr.npubToHex(npub)?.lowercase().orEmpty(), NsiteHostLogic.mayHost(mode), !external) }
        .stateIn(viewModelScope, SharingStarted.Eagerly, Account())

    fun load() = host.load()
    fun missing(): NsiteNode.Why? = host.missing()
    fun setOn(key: String, on: Boolean) = host.setOn(key, on)
    fun setStartWithApp(on: Boolean) = host.setStartWithApp(on)
}
