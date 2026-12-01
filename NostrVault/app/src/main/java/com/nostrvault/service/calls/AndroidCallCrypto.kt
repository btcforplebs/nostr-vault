package com.nostrvault.service.calls

import android.util.Log
import com.nostrvault.relay.HavenBridge
import com.nostrvault.relay.VerifiedEvents
import com.nostrvault.service.DMCrypto
import com.nostrvault.service.DMService
import com.nostrvault.service.EventPublisher
import com.nostrvault.service.NIP44Service
import com.nostrvault.service.NIP46Service
import com.nostrvault.service.NostrService
import com.nostrvault.service.dmCryptoMode
import com.nostrvault.service.ensureDmBunkerConnected
import com.nostrvault.service.resolvePrivateKey
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonObject
import javax.inject.Inject
import javax.inject.Singleton

/**
 * [CallCrypto] for the active account, whatever holds its key: a key in the app, Amber (NIP-55), or a
 * bunker (NIP-46). Same signer routes as DMs ([dmCryptoMode]).
 *
 * Amber: a tap (call, accept, decline, hang up) may open Amber's screen; everything that happens with
 * nobody tapping (candidates, busy, opening an incoming wrap) is silent only, so a call never floods
 * the signer with approval screens. An Amber account that hasn't allowed silent NIP-44 decrypt can
 * place calls but can't hear them ring.
 */
@Singleton
class AndroidCallCrypto @Inject constructor(
    private val nostrService: NostrService,
    private val dmService: DMService,
) : CallCrypto {

    override suspend fun signInner(kind: Int, content: String, tags: List<List<String>>, userInitiated: Boolean): String? {
        if (NipAcKind.of(kind) == null) return null // NIP-AC kinds only: never a list (UserListSignGuardTest)
        val account = nostrService.activeHexPubkey.ifEmpty { return null }
        val event = runCatching {
            nostrService.signEventAsync(kind = kind, content = content, tags = tags, silentOnly = !userInitiated)
        }.getOrNull() ?: return null
        // A signer paired to another account signs happily as that one; the other side would drop it.
        if (event.pubkey != account || event.kind != kind) {
            Log.w(TAG, "call signal signed as another account or kind — dropped")
            return null
        }
        return EventPublisher.serializeSignedEvent(event)
    }

    override fun wrap(innerJson: String, recipient: String): String? {
        val parts = HavenBridge.generateKeyPair()?.split(":")?.takeIf { it.size == 2 } ?: return null
        val (sk, pk) = parts
        val encrypted = NIP44Service.encrypt(innerJson, recipient, sk) ?: return null
        val unsigned = EventPublisher.buildUnsignedEvent(
            pubkey = pk,
            kind = NipAcEvent.WRAP_KIND,
            content = encrypted,
            tags = listOf(listOf("p", recipient)),
        )
        return EventPublisher.signWithGoBackend(unsigned, sk)
    }

    override suspend fun unwrapContent(content: String, wrapPubkey: String): String? = withContext(Dispatchers.IO) {
        when (dmService.dmCryptoMode()) {
            DMCrypto.LOCAL -> dmService.resolvePrivateKey()?.let { NIP44Service.decrypt(content, wrapPubkey, it) }
            DMCrypto.AMBER -> dmService.amberSignerService.nip44Decrypt(content, wrapPubkey, silentOnly = true)
            DMCrypto.BUNKER ->
                if (dmService.ensureDmBunkerConnected(nostrService.activeHexPubkey)) NIP46Service.nip44Decrypt(wrapPubkey, content) else null
            DMCrypto.NONE -> null
        }
    }

    override fun verify(event: JsonObject): Boolean = VerifiedEvents.verify(event)

    private companion object {
        const val TAG = "Calls"
    }
}
