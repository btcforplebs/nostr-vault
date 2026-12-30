package com.nostrvault.service

import com.nostrvault.data.remote.WebSocketClient
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.update

/**
 * Relays that turned a DM read away until this account signs in, by [DMReadAuth.relayKey].
 *
 * Each read is a connection of its own, so with a signer every one of them is turned away again. While the live
 * socket there is signed in, new messages come in over that one, and there is nothing to ask for.
 */
internal fun DMService.noteDmSignIn(url: String, step: DMReadAuth.Step, tapped: Boolean = false) {
    val key = DMReadAuth.relayKey(url)
    if (tapped && step is DMReadAuth.Step.GiveUp) noteSignInAnswer(signed = step.why != DMReadAuth.NOT_SIGNED)
    if (tapped && step is DMReadAuth.Step.Resend) noteSignInAnswer(signed = true)
    when (step) {
        DMReadAuth.Step.None -> Unit
        is DMReadAuth.Step.Ask -> relaysNeedingSignIn.update { if (isSignedInLive(key)) it - key else it + key }
        // The signer didn't answer or said no: the tap is offered again. A relay that said no itself isn't helped by one.
        is DMReadAuth.Step.GiveUp ->
            relaysNeedingSignIn.update { if (step.why == DMReadAuth.NOT_SIGNED) it + key else it - key }
        is DMReadAuth.Step.Sign, is DMReadAuth.Step.Resend -> relaysNeedingSignIn.update { it - key }
    }
}

/** The list belongs to the main thread; replaced while it is read here, the answer is no and the next read asks again. */
private fun DMService.isSignedInLive(key: String): Boolean = runCatching {
    liveExternalClients.any {
        DMReadAuth.relayKey(it.url) == key && it.relayAuthAccepted &&
            it.connectionState.value == WebSocketClient.ConnectionState.CONNECTED
    }
}.getOrDefault(false)

/** A signer with a saved "no" answers a tap at once and shows nothing, so the tap looked dead. */
internal fun DMService.noteSignInAnswer(signed: Boolean) { signerRefusedSignIn.value = !signed }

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
