package com.nostrvault.service

import java.net.URLDecoder

/**
 * M10 (Logen 2026-12-13): a Wallet Connect link may carry `lud16=`, the
 * wallet's lightning address (Zeus adds it by default). Nostr Vault offers it
 * as the profile's lightning address; nothing is published until the person
 * taps Use it. "Not now" is remembered per account and address, so the offer
 * comes back only for a different address. Apple twin:
 * `WalletLightningAddress.swift`.
 */
object WalletLightningAddress {
    private const val SCHEME = "nostr+walletconnect:"

    /** The `lud16` in [uri], lowercased, when it looks like `name@domain.tld`. */
    fun fromLink(uri: String?): String? {
        val text = uri?.trim() ?: return null
        if (!text.lowercase().startsWith(SCHEME)) return null
        val query = text.substringAfter('?', "").substringBefore('#')
        if (query.isEmpty()) return null
        val raw = query.split('&').firstNotNullOfOrNull { pair ->
            val name = pair.substringBefore('=')
            if (name.equals("lud16", ignoreCase = true) && pair.contains('=')) pair.substringAfter('=') else null
        } ?: return null
        // Percent-decoded by hand: android.net.Uri is a stub in JVM tests.
        val decoded = runCatching { URLDecoder.decode(raw.replace("+", "%2B"), "UTF-8") }.getOrNull() ?: return null
        val address = decoded.trim().lowercase()
        return address.takeIf { isAddress(it) }
    }

    /** `name@domain.tld`: one `@`, no spaces, a dot inside the domain. */
    fun isAddress(s: String): Boolean {
        val parts = s.split('@')
        if (parts.size != 2 || parts[0].isEmpty()) return false
        val domain = parts[1]
        if (!domain.contains('.') || domain.startsWith('.') || domain.endsWith('.')) return false
        return s.none { it.isWhitespace() }
    }

    /**
     * The address to offer: the link has one, the profile shows a different
     * one (or none), and the person hasn't said Not now to it.
     */
    fun offer(uri: String?, profileLud16: String?, dismissed: Set<String>, account: String): String? {
        if (account.isEmpty()) return null
        val address = fromLink(uri) ?: return null
        val current = profileLud16?.trim()?.lowercase().orEmpty()
        if (current == address || dismissKey(account, address) in dismissed) return null
        return address
    }

    fun dismissKey(account: String, address: String): String = account.lowercase() + "|" + address

    // The words, the same as Apple's WalletLightningAddressOffer.
    const val TITLE = "Receive zaps in this wallet?"
    const val USE = "Use it"
    const val SAVING = "Saving…"
    const val NOT_NOW = "Not now"
    const val REFUSED = "Not saved: no relay accepted the profile change. Try again."

    fun message(address: String, current: String?): String {
        val sb = StringBuilder(
            "Your wallet link came with the lightning address $address. " +
                "Put it on your profile so zaps to you land in this wallet."
        )
        current?.trim()?.takeIf { it.isNotEmpty() }?.let { sb.append(" It replaces $it.") }
        return sb.append(" Nothing changes until you tap Use it.").toString()
    }

    fun saved(address: String): String = "$address is your lightning address now."

    // The Wallet screen's Lightning address field (moved from Edit Profile, Logen 2026-12-14).
    const val FIELD_TITLE = "Lightning address"
    const val FIELD_PLACEHOLDER = "you@walletofsatoshi.com"
    const val FIELD_CAPTION = "Where people send you zaps. Saving changes only this on your profile."
    const val FIELD_SAVE = "Save"
    const val FIELD_INVALID = "That doesn't look like a lightning address (name@domain.com)."
    const val FIELD_CLEARED = "Lightning address removed from your profile."
    const val FIELD_READ_ONLY = "Sign in with your key to change it."

    /** The done line under the field; an empty address means it was removed. */
    fun fieldSaved(address: String): String = if (address.isEmpty()) FIELD_CLEARED else saved(address)
}
