package com.nostrvault.setup

import com.nostrvault.relay.HavenBridge

// What sign-in and Settings › Add Account say and check about an [IdentityInput], in one place.

/**
 * Whether a pasted key is complete: a one-character typo is a different,
 * valid-looking key, so the checksum is checked before Continue.
 */
internal fun identityChecksumOK(input: IdentityInput): Boolean = when (input) {
    is IdentityInput.PublicKey -> HavenBridge.decodeNpub(input.key) != null
    is IdentityInput.SecretKey -> HavenBridge.nsecToHex(input.key) != null
    else -> true
}

/**
 * The public key of a pasted secret key. A Kotlin function around the Go core's native one, which a unit test
 * can't stand in for.
 */
internal object IdentityKeys {
    fun publicKey(secretKeyHex: String): String? = HavenBridge.getPublicKey(secretKeyHex)
}

internal object IdentityInputText {
    const val INCOMPLETE_KEY = "That key doesn't look complete."
    const val WRONG_PASSWORD = "That password didn't unlock the key."
    const val SIGNER_NOT_REACHED = "Couldn't connect to the signer. Check the link and that the signer is online."
    fun nameNotFound(name: String) = "Couldn't find $name. Check the spelling, or paste your npub."
}
