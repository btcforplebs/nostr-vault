package com.nostrvault.service

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.relay.HavenConfig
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
    /** The NWC link: the only wallet the app pays from. */
    val hasNWC: Boolean = false,
    /** Wallet › Zaps › "Zap buttons on posts". */
    val zapButtonsOn: Boolean = false,
    val canSign: Boolean = false,
) {
    val hasWallet: Boolean get() = hasNWC
    val canZap: Boolean get() = hasWallet && zapButtonsOn && canSign
}

/**
 * Read-only source of [WalletState]: recomputed when the config changes
 * (NWC link, switch, account) and when [refresh] is called after something
 * outside the config changed (who can sign).
 */
@Singleton
class WalletStatus internal constructor(
    config: StateFlow<HavenConfig>,
    /** The active account; its own flow, as ConfigStore sets it after the config on a switch. */
    activeAccountHex: StateFlow<String>,
    private val canSign: () -> Boolean,
    scope: CoroutineScope,
) {
    @Inject constructor(
        configStore: ConfigStore,
        nostrService: NostrService,
    ) : this(
        config = configStore.config,
        activeAccountHex = configStore.activeAccountHexPubkey,
        canSign = { !nostrService.isReadOnlyAccount() },
        scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate),
    )

    private val ticks = MutableStateFlow(0)

    val state: StateFlow<WalletState> = combine(config, activeAccountHex, ticks) { c, _, _ -> compute(c) }
        .stateIn(scope, SharingStarted.Eagerly, compute(config.value))

    fun current(): WalletState = state.value

    /** Look again at what the config doesn't hold (whether the account can sign). */
    fun refresh() { ticks.value++ }

    private fun compute(config: HavenConfig): WalletState {
        return WalletState(
            hasNWC = !config.nwcURI.isNullOrBlank(),
            zapButtonsOn = config.zapButtonsOn(),
            canSign = canSign(),
        )
    }
}
