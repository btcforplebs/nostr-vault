package com.nostrvault.ui.screens.wallet

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.service.NostrService
import com.nostrvault.service.WalletStatus
import com.nostrvault.service.isReadOnlyAccount
import com.nostrvault.service.cashu.CashuException
import com.nostrvault.service.cashu.CashuWallets
import com.nostrvault.service.cashu.MintChoice
import com.nostrvault.service.cashu.MintInfo
import com.nostrvault.service.cashu.MintRecommendations
import com.nostrvault.service.cashu.PayZapsWith
import com.nostrvault.service.cashu.ZapWallet
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import javax.inject.Inject

/**
 * Setting up the built-in Cashu wallet (D3): the mint list, the pasted mint,
 * and Create. Nothing is ticked for the user, and Create never leaves an
 * account with a wallet that holds no mint. Apple twin: `WalletCashuSetup.swift`.
 */
@HiltViewModel
class WalletCashuSetupViewModel @Inject constructor(
    private val recommendations: MintRecommendations,
    private val cashuWallets: CashuWallets,
    private val walletStatus: WalletStatus,
    private val payZapsWith: PayZapsWith,
    private val configStore: ConfigStore,
    private val nostrService: NostrService,
) : ViewModel() {
    private val _choices = MutableStateFlow(MintRecommendations.merge(emptyMap()))
    val choices = _choices.asStateFlow()

    /** True while the recommendations from people you follow are being read. */
    private val _loading = MutableStateFlow(false)
    val loading = _loading.asStateFlow()

    private val _selected = MutableStateFlow<Set<String>>(emptySet())
    val selected = _selected.asStateFlow()

    private val _checking = MutableStateFlow(false)
    val checking = _checking.asStateFlow()

    private val _pasteError = MutableStateFlow<String?>(null)
    val pasteError = _pasteError.asStateFlow()

    private val _creating = MutableStateFlow(false)
    val creating = _creating.asStateFlow()

    private val _error = MutableStateFlow<String?>(null)
    val error = _error.asStateFlow()

    /** Pasted mints the user checked, by URL, so their NUT-06 names show. */
    private val pasted = LinkedHashMap<String, MintChoice>()

    fun load() {
        if (_loading.value) return
        val me = nostrService.activeHexPubkey
        viewModelScope.launch {
            _loading.value = true
            val found = try {
                recommendations.load(me)
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                MintRecommendations.merge(emptyMap())
            }
            _choices.value = withPasted(found)
            _loading.value = false
        }
    }

    fun toggle(url: String) {
        _selected.value = if (url in _selected.value) _selected.value - url else _selected.value + url
        _error.value = null
    }

    fun clearPasteError() { _pasteError.value = null }

    /** Reads a pasted mint's NUT-06 info; a mint that takes sats joins the list, ticked. */
    fun checkPasted(raw: String, onAdded: () -> Unit) {
        if (_checking.value) return
        val url = MintRecommendations.normalize(raw)
        if (url == null) {
            _pasteError.value = "That isn't a mint address. It starts with https://"
            return
        }
        viewModelScope.launch {
            _checking.value = true
            _pasteError.value = null
            val info: MintInfo? = recommendations.info(url)
            _checking.value = false
            when {
                info == null -> _pasteError.value = "That mint didn't answer. Check the address and try again."
                !info.sat -> _pasteError.value = "This mint doesn't take sats."
                else -> {
                    val known = _choices.value.firstOrNull { it.url == info.url }
                    pasted[info.url] = known ?: MintChoice(info.url, info.name)
                    _choices.value = withPasted(_choices.value)
                    _selected.value = _selected.value + info.url
                    onAdded()
                }
            }
        }
    }

    private fun withPasted(list: List<MintChoice>): List<MintChoice> =
        pasted.values.filter { p -> list.none { it.url == p.url } } + list

    /**
     * Creates the wallet with the ticked mints. A mint that doesn't answer or
     * doesn't take sats is left out; if none could be added, the new wallet is
     * removed again. [onDone] runs once the wallet has at least one mint, with a
     * note naming any mint that was left out.
     */
    fun create(onDone: (note: String?) -> Unit) {
        val urls = _selected.value.toList()
        if (urls.isEmpty() || _creating.value) return
        val hex = nostrService.activeHexPubkey
        if (nostrService.isReadOnlyAccount()) {
            _error.value = "This account is view-only. Add its key to set up a wallet."
            return
        }
        viewModelScope.launch {
            _creating.value = true
            _error.value = null
            try {
                // Never make a second wallet over one that's already here.
                val existed = cashuWallets.exists(hex)
                val wallet = cashuWallets.wallet(hex, create = true)
                val failed = mutableListOf<String>()
                // The engine saves a mint before loading its keysets, so a mint
                // whose keysets fail stays in the wallet (Tron M1 on #3532):
                // take out any such mint this set-up brought in, never one that
                // was there before. remove_mint refuses a mint holding money.
                val before = wallet.mints().toSet()
                for (url in urls) {
                    val name = _choices.value.firstOrNull { it.url == url }?.name ?: url
                    try {
                        val summary = wallet.addMint(url)
                        if (!summary.sat) {
                            if (summary.url !in before) runCatching { wallet.removeMint(summary.url) }
                            failed += name
                        }
                    } catch (e: CancellationException) {
                        throw e
                    } catch (_: Exception) {
                        val added = MintRecommendations.normalize(url) ?: url
                        if (added !in before) runCatching { wallet.removeMint(added) }
                        failed += name
                    }
                }
                val mints = wallet.mints()
                if (mints.isEmpty()) {
                    if (!existed) cashuWallets.discardIfEmpty(hex, wallet, mints, wallet.balance().total)
                    _error.value = "None of those mints answered, so no wallet was made. Try again, or pick another mint."
                    return@launch
                }
                val first = !walletStatus.current().hasWallet
                if (first) configStore.update { it.withWalletConnected() }
                payZapsWith.walletAdded(ZapWallet.CASHU, hex)
                walletStatus.refresh()
                onDone(
                    if (failed.isEmpty()) null
                    else "${failed.joinToString()} didn't answer, so it wasn't added. You can add it later.",
                )
            } catch (e: CancellationException) {
                throw e
            } catch (e: CashuException) {
                _error.value = e.userMessage
            } catch (e: Exception) {
                _error.value = "Couldn't set up the wallet: ${e.message ?: "unknown error"}"
            } finally {
                _creating.value = false
            }
        }
    }
}
