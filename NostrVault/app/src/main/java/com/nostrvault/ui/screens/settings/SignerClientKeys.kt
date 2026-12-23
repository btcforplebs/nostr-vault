package com.nostrvault.ui.screens.settings

import com.nostrvault.relay.HavenBridge

/**
 * The app key each signer login that is still running, or not yet closed, uses. A login cancelled and tried again can
 * be answered from the first try's session, which the signer only knows by the first try's key: saving a new one
 * would leave an account that can't sign after a restart. So a retry gets the same key.
 *
 * In memory only, never logged, and forgotten when the last login to that signer is done.
 */
internal object SignerClientKeys {
    /** Not a data class: its text form must not show the secret. */
    class Key(val secret: String, val pubkey: String)

    private class Held(val key: Key) { var logins = 0 }

    private val held = HashMap<String, Held>()

    /**
     * The key to log in to [signer] with: [paired] when a pairing already made one, else the running login's, else a
     * new one. Null when none could be made. Each call that returns a key is matched by one [letGo].
     */
    @Synchronized fun hold(signer: String, paired: Key?): Key? {
        val entry = held[signer.lowercase()]
            ?: Held(paired ?: newKey() ?: return null).also { held[signer.lowercase()] = it }
        entry.logins++
        return paired ?: entry.key
    }

    @Synchronized fun letGo(signer: String) {
        val entry = held[signer.lowercase()] ?: return
        if (--entry.logins <= 0) held.remove(signer.lowercase())
    }

    private fun newKey(): Key? {
        val parts = HavenBridge.generateKeypair()?.split(":") ?: return null
        return if (parts.size == 2) Key(parts[0], parts[1]) else null
    }
}
