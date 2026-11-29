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
