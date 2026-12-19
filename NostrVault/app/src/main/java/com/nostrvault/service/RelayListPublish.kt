package com.nostrvault.service

import kotlinx.coroutines.CancellationException

/**
 * How a Settings > Relays Save of the relay list (kind 10002) or DM inbox
 * (kind 10050) ended: null when it went out (or nothing had to), else why it
 * didn't, in words the Relays page shows. A list that isn't published stays
 * held on this device (RelayMatrixViewModel.save).
 */
object RelayListPublish {
    const val NO_ACCOUNT = "there is no account to sign it"
    const val NOT_READ = "your relays didn't answer, so the newest copy couldn't be read"
    const val STALE = "the newest copy your relays sent was older than the one this page opened with"
    /** An added account's list, asked for while another account is active (#3939): never signed by that one. */
    const val ACCOUNT_CHANGED = "the account changed, so it wasn't signed as this one"

    /**
     * How a list for [account] (hex) is signed (#3939): `forceOwner = true` for the owner's ([ownerHex]), false for
     * the active added account's ([activeHex]), so its own key signs it; null for any other (the account changed
     * while Save waited): never signed.
     */
    fun forceOwnerFor(account: String, ownerHex: String, activeHex: String): Boolean? = when {
        account.isBlank() -> null
        account.equals(ownerHex, ignoreCase = true) -> true
        account.equals(activeHex, ignoreCase = true) -> false
        else -> null
    }

    /**
     * [event] when [account] signed it; else throws, so [signThenPost] reports it and posts nothing. A switch while
     * the lookup waited would otherwise put this account's list out under the other account's key (#3939).
     */
    fun signedBy(account: String, event: NostrEvent?): NostrEvent? {
        if (event != null && !event.pubkey.equals(account, ignoreCase = true)) throw IllegalStateException(ACCOUNT_CHANGED)
        return event
    }

    /** A signer that threw or gave nothing back: the bunker refused, timed out or isn't connected. */
    fun notSigned(why: String?): String =
        "your signer didn't sign it" + (why?.trim()?.takeIf { it.isNotEmpty() }?.let { " ($it)" } ?: "")

    /**
     * Signs with [sign], then posts with [post]. null once posted; the reason when nothing was
     * signed. signAndPost, which this replaces here, logged a failed sign and let Save report it as
     * published.
     */
    suspend fun signThenPost(sign: suspend () -> NostrEvent?, post: (NostrEvent) -> Unit): String? {
        val event = try {
            sign()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            return notSigned(e.message)
        } ?: return notSigned(null)
        post(event)
        return null
    }
}
