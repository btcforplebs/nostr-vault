package com.nostrvault.ui.screens.dashboard

/**
 * The hex keys of a list of npubs, decoded once per list (V-D16): every Notes,
 * Likes and Zaps row asked whether its author is whitelisted, and each ask
 * bech32-decoded the whole whitelist again.
 */
internal class DecodedNpubs(private val decode: (String) -> String?) {
    private var lastNpubs: List<String>? = null
    private var lastHex: Set<String> = emptySet()

    @Synchronized
    fun of(npubs: List<String>?): Set<String> {
        if (npubs == null) return emptySet()
        if (npubs == lastNpubs) return lastHex
        return npubs.mapNotNull(decode).toSet().also { lastNpubs = npubs; lastHex = it }
    }
}
