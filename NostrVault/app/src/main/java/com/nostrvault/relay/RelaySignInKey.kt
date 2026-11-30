package com.nostrvault.relay

import android.util.Log

/**
 * Hands the Go engine the owner's key for its own NIP-42 sign-in to the
 * owner's relays (haven-go relay_signin.go): import, catch-up and the copy of
 * each post run on the engine's sockets, and a paid relay in the owner's list
 * refused them unsigned. Only when the owner signs with a key in the app; a
 * bunker or Amber owner, or a read-only npub, hands over nothing, and the
 * engine marks those relays "needs sign-in". Never a mesh or device key: the
 * engine also refuses any key that isn't the owner's. Called before every
 * [HavenBridge.startRelay]; Go keeps it in memory only.
 */
object RelaySignInKey {
    private const val TAG = "RelaySignInKey"

    /** The owner's hex key when the owner signs locally, else "". */
    fun keyFor(config: HavenConfig): String =
        if (config.ownerNpub.isNotEmpty() && config.effectiveSigningMode(config.ownerNpub) == "local") {
            config.ownerHexKey?.trim().orEmpty()
        } else {
            ""
        }

    fun push(config: HavenConfig) {
        val rc = HavenBridge.setRelaySignInKey(keyFor(config))
        if (rc != 0) Log.w(TAG, "the engine did not take the sign-in key ($rc)")
    }
}
