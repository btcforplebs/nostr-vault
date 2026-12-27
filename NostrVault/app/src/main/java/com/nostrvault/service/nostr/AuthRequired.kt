package com.nostrvault.service

/**
 * Whether a relay's reason (CLOSED or OK false) asks for a sign-in. NIP-01 puts `auth-required:` first, but
 * relay.nostr.net writes `ERROR: auth-required: ...`. This only reads the words: whether to sign in there is decided
 * by the caller, and [anywhere] is for relays of the account's own lists only.
 */
object AuthRequired {
    private const val PREFIX = "auth-required"

    fun first(reason: String?): Boolean = reason.orEmpty().startsWith(PREFIX)

    fun anywhere(reason: String?): Boolean = first(reason) || reason.orEmpty().contains("$PREFIX:", ignoreCase = true)
}
