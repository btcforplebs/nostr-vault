package com.nostrvault.ui.screens.browser

/**
 * Which links the in-app browser hands to another app by itself (iOS/Mac twin: InAppBrowserNavigation's
 * hand-off check, still owed there; spec RESEARCH/NV_XSS_CHECK_2026_12_10.md A1).
 *
 * Only `mailto:`, `tel:` and `nostr:` go straight through (and `http(s)`, which goes to the system browser).
 * Everything else, `lightning:`, `bitcoin:`, `nostr+walletconnect:`, `nostrconnect:`, `intent:` or a scheme we
 * don't know, is shown to the reader first: a page could otherwise hand a wallet an invoice or a connect link
 * with one tap the page asked for.
 */
internal object ExternalLink {
    private val DIRECT = setOf("mailto", "tel", "nostr", "http", "https")

    /** The lower-cased scheme of [url], or null when it has none we can read. */
    fun scheme(url: String): String? {
        val colon = url.indexOf(':')
        if (colon <= 0) return null
        val s = url.substring(0, colon).trim().lowercase()
        if (!s[0].isLetter() || s.any { !(it.isLetterOrDigit() || it == '+' || it == '-' || it == '.') }) return null
        return s
    }

    /** True when [url] may open in another app without asking first. */
    fun opensDirectly(url: String): Boolean = scheme(url) in DIRECT

    /** [url] as the "Open in another app?" dialog shows it: whole, unless it is very long. */
    fun shown(url: String, max: Int = 400): String = if (url.length <= max) url else url.take(max) + "…"
}
