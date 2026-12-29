package com.nostrvault.data.podcast

import android.content.Context
import android.util.Log
import com.nostrvault.relay.HavenBridge
import com.nostrvault.service.EventPublisher
import com.nostrvault.service.NostrEvent
import com.nostrvault.service.NostrService
import com.nostrvault.service.VaultSocket
import com.nostrvault.util.SecretKeyLeak
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import javax.inject.Inject
import javax.inject.Singleton

/**
 * The one place a show key signs (F4 design §2b, Tron L1). Everything a show key signs goes through [sign], which
 * refuses any kind outside [ShowKeyRules.ALLOWED_KINDS], deletions of anything the show didn't sign, a show key equal
 * to the owner's, and profile/episode/show events while the key is on this phone only (Tron M2). Each signature is
 * logged so the theft alarm can tell our events from a thief's. Logs name the kind only, never content.
 * Apple twin `ShowSigner.swift`.
 */
@Singleton
class ShowSigner @Inject constructor(
    @ApplicationContext context: Context,
    private val nostrService: NostrService,
) {
    val state = ShowKeyState(context)
    private val json = Json { ignoreUnknownKeys = true }

    /** The active account (hex): the only owner whose shows sign. */
    val activeOwner: String get() = nostrService.activeHexPubkey.lowercase()

    /**
     * A new random show key, saved before it is returned (hex pubkey). Same generator as account creation (the Go
     * core's crypto/rand, valid scalar). Never derived from the owner key, so bunker and Amber owners can make one
     * and a show can change hands. Null when the key couldn't be made or saved, or [owner] isn't active.
     */
    fun create(owner: String): String? {
        val o = owner.lowercase()
        if (o.isEmpty() || activeOwner != o) return null
        val parts = runCatching { HavenBridge.generateKeyPair() }.getOrNull()?.split(":") ?: return null
        if (parts.size != 2) return null
        val sk = parts[0].lowercase()
        val show = derivedPubkey(sk) ?: return null
        if (show == o || show != parts[1].lowercase()) return null
        if (ShowKeyStore.save(sk, show, o) != ShowKeyStore.SaveResult.Saved) {
            Log.w(TAG, "couldn't save a new show key")
            return null
        }
        state.markOwned(show, System.currentTimeMillis() / 1000)
        return show
    }

    /** [owner]'s show key as hex, checked against the pubkey it's filed under. Null when absent or mismatched. */
    fun secretHex(show: String, owner: String): String? {
        val sk = ShowKeyStore.secretHex(show, owner) ?: return null
        return sk.takeIf { derivedPubkey(it) == show.lowercase() }
    }

    sealed class SignError(message: String) : Exception(message) {
        class NoKey : SignError("no key for this show")
        class AccountChanged : SignError("the account changed")
        class Refused(why: String) : SignError(why)
        class Failed : SignError("couldn't sign")
    }

    /** The signed event, dated no earlier than [notBefore], or throws [SignError]. */
    fun sign(
        kind: Int, content: String, tags: List<List<String>>, show: String, owner: String, notBefore: Long = 0,
    ): NostrEvent {
        val s = show.lowercase()
        val o = owner.lowercase()
        // The caller's owner is not trusted: only the active account's shows sign.
        if (o.isEmpty() || activeOwner != o) throw SignError.AccountChanged()
        ShowKeyRules.refusal(kind, tags, s, o, state.log(s).set, state.isSafe(s, o))?.let { why ->
            Log.w(TAG, "refused kind $kind")
            throw SignError.Refused(why)
        }
        // Never a working nsec in a show event either.
        if (SecretKeyLeak.eventLeaksKey(kind, content, tags)) throw SignError.Refused("carries a private key")
        val sk = secretHex(s, o) ?: throw SignError.NoKey()
        val unsigned = EventPublisher.buildUnsignedEvent(pubkey = s, kind = kind, content = content, tags = tags, notBefore = notBefore)
        val signed = EventPublisher.signWithGoBackend(unsigned, sk) ?: throw SignError.Failed()
        val event = runCatching { VaultSocket.eventOf(json.parseToJsonElement(signed).jsonObject) }.getOrNull()
            ?.takeIf { it.pubkey.lowercase() == s } ?: throw SignError.Failed()
        state.recordSigned(s, event.id)
        return event
    }

    companion object {
        private const val TAG = "ShowSigner"

        fun derivedPubkey(secretHex: String): String? =
            runCatching { HavenBridge.getPublicKey(secretHex) }.getOrNull()?.lowercase()
                ?.takeIf { ShowKeyRules.isHexKey(it) && it.any { c -> c != '0' } }
    }
}
