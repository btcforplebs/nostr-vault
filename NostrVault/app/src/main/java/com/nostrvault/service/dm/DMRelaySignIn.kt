package com.nostrvault.service

import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.update

/** Relays that turned a DM read away until this account signs in, by [DMReadAuth.relayKey]. */
internal fun DMService.noteDmSignIn(url: String, step: DMReadAuth.Step) {
    val key = DMReadAuth.relayKey(url)
    when (step) {
        DMReadAuth.Step.None -> Unit
        is DMReadAuth.Step.Ask -> relaysNeedingSignIn.update { it + key }
        // The signer didn't answer or said no: the tap is offered again. A relay that said no itself isn't helped by one.
        is DMReadAuth.Step.GiveUp ->
            relaysNeedingSignIn.update { if (step.why == DMReadAuth.NOT_SIGNED) it + key else it - key }
        is DMReadAuth.Step.Sign, is DMReadAuth.Step.Resend -> relaysNeedingSignIn.update { it - key }
    }
}

/**
 * The relays senders use to reach you (your message relays, set here or
 * published) that wait for a sign-in only a tap can give. Other relays that
 * ask stay on their own page: nothing is missing without them.
 */
internal val DMService.messageRelaysToSignIn: Flow<List<String>>
    get() = combine(
        relaysNeedingSignIn, nostrService.dmRelayLists, configStore.config, configStore.activeAccountHexPubkey,
    ) { waiting, published, _, account ->
        if (waiting.isEmpty() || account.isEmpty()) return@combine emptyList()
        DMReadAuth.fetchRelays(listOf(ownDMInboxRelays(account), published[account].orEmpty()), Int.MAX_VALUE)
            .filter { DMReadAuth.relayKey(it) in waiting && RelayAuthResponder.canSignInNow(it) }
    }.distinctUntilChanged()
