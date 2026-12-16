package com.nostrvault.service

import com.nostrvault.data.model.FeedProfile

/**
 * The one place that picks a profile's zap address: lud16 when set,
 * otherwise lud06 (as "lnurl:<bech32>"), otherwise none. A user who moved
 * to a new lightning address often leaves an old lud06 behind; reading
 * lud06 first paid the old wallet (Logen 2026-12-16, iOS ZapAddress.of).
 *
 * A lud16 counts as set when it is a name@host address or an LNURL some
 * clients put there; any other text in it is not payable, so lud06 is used.
 */
object ZapAddress {
    const val LNURL_PREFIX = "lnurl:"

    fun of(lud16: String?, lud06: String?): String? {
        val address = lud16?.trim()?.takeIf { it.isNotEmpty() }
        if (address != null && (address.contains("@") || address.lowercase().startsWith("lnurl"))) return address
        val lnurl = lud06?.trim()?.takeIf { it.isNotEmpty() }
        if (lnurl != null) return LNURL_PREFIX + lnurl.removePrefix(LNURL_PREFIX).removePrefix("LNURL:")
        return null
    }

    fun of(profile: FeedProfile?): String? = profile?.let { of(it.lud16, it.lud06) }

    /** The address without the "lnurl:" marker, as the zap request's `lnurl` tag and the resolver take it. */
    fun bare(address: String): String = address.removePrefix(LNURL_PREFIX).removePrefix("LNURL:")

    /** True for a name@host lightning address; false for an LNURL. */
    fun isLightningAddress(address: String): Boolean = !address.startsWith(LNURL_PREFIX) && address.contains("@")

    /** Asks the provider behind [address] (from [of]) for its pay details. */
    suspend fun resolve(address: String): LNURLPayResponse =
        if (isLightningAddress(address)) LNURLService.resolveAddress(address) else LNURLService.resolveRawLNURL(bare(address))
}
