package com.nostrvault.service

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.relay.HavenConfig
import com.nostrvault.service.cashu.CashuWallets
import com.nostrvault.service.cashu.PayZapsWith
import com.nostrvault.service.cashu.ZapWallet
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.stateIn
import javax.inject.Inject
import javax.inject.Singleton

/**
 * What the active account can do with zaps right now (wallet plan §2d). Every
 * bolt and every "has a wallet" check reads this instead of retyping
 * `nwcURI` non-empty.
 */
data class WalletState(
    val hasNWC: Boolean = false,
    /** The active account has a Cashu wallet on this device. */
    val hasCashu: Boolean = false,
    /** Null with no wallet; otherwise the wallet that pays ([WalletStatus.payerFor]). */
    val payer: ZapWallet? = null,
    /** Wallet › Zaps › "Zap buttons on posts". */
    val zapButtonsOn: Boolean = false,
    val canSign: Boolean = false,
) {
    val hasWallet: Boolean get() = hasNWC || hasCashu
    val canZap: Boolean get() = hasWallet && zapButtonsOn && canSign
}

/**
 * Read-only source of [WalletState]: recomputed when the config changes
 * (NWC link, switch, account) and when [refresh] is called after something
 * outside the config changed (a Cashu wallet file, the "Pay zaps from" choice).
 */
@Singleton
class WalletStatus internal constructor(
    config: StateFlow<HavenConfig>,
    /** The active account; its own flow, as ConfigStore sets it after the config on a switch. */
    activeAccountHex: StateFlow<String>,
    private val activeHex: () -> String,
    private val cashuExists: (String) -> Boolean,
    private val storedPayer: (String) -> ZapWallet?,
    private val canSign: () -> Boolean,
    scope: CoroutineScope,
) {
    @Inject constructor(
        configStore: ConfigStore,
        nostrService: NostrService,
        cashuWallets: CashuWallets,
        payZapsWith: PayZapsWith,
    ) : this(
        config = configStore.config,
        activeAccountHex = configStore.activeAccountHexPubkey,
        activeHex = { nostrService.activeHexPubkey },
        cashuExists = cashuWallets::exists,
        storedPayer = payZapsWith::stored,
        canSign = { !nostrService.isReadOnlyAccount() },
        scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate),
    )

    private val ticks = MutableStateFlow(0)

    val state: StateFlow<WalletState> = combine(config, activeAccountHex, ticks) { c, _, _ -> compute(c) }
        .stateIn(scope, SharingStarted.Eagerly, compute(config.value))

    fun current(): WalletState = state.value

    /** Look again at what the config doesn't hold (Cashu wallet file, payer choice). */
    fun refresh() { ticks.value++ }

    private fun compute(config: HavenConfig): WalletState {
        val hex = activeHex()
        val hasNwc = !config.nwcURI.isNullOrBlank()
        val hasCashu = hex.isNotEmpty() && cashuExists(hex)
        return WalletState(
            hasNWC = hasNwc,
            hasCashu = hasCashu,
            payer = payerFor(hasNwc, hasCashu, storedPayer(hex)),
            zapButtonsOn = config.zapButtonsOn(),
            canSign = canSign(),
        )
    }

    companion object {
        /**
         * The wallet that pays: the only one there is, or with both, the stored
         * choice (written when a wallet is added, so the last added wins). Never
         * a wallet that isn't there.
         */
        fun payerFor(hasNwc: Boolean, hasCashu: Boolean, stored: ZapWallet?): ZapWallet? = when {
            hasNwc && hasCashu -> stored ?: ZapWallet.NWC
            hasNwc -> ZapWallet.NWC
            hasCashu -> ZapWallet.CASHU
            else -> null
        }
    }
}
