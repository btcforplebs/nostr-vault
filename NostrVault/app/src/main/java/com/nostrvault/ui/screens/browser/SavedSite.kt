package com.nostrvault.ui.screens.browser

import com.nostrvault.fips.FipsUrl
import com.nostrvault.fips.MeshPage
import kotlinx.serialization.Serializable
import java.text.BreakIterator
import java.util.UUID

/**
 * One site the reader saved in the in-app browser: a name they chose and the exact address. Only `.fips` sites
 * (any port) and http(s) pages can be one (iOS/Mac: SavedSite.swift).
 */
@Serializable
internal data class SavedSite(
    val id: String = UUID.randomUUID().toString(),
    val name: String,
    /** As [addressFor] writes it: `http://<npub>.fips:<port>/…` or http(s). */
    val address: String,
) {
    /** Read over the mesh, not the internet. */
    val isMesh: Boolean get() = FipsUrl.meshNpub(address) != null

    /**
     * The address as the list shows it. It starts with the host, so a long path is what gets cut off, and an npub
     * is shortened to keep the port in view. A plain http web page keeps its `http://`.
     */
    val shownAddress: String
        get() {
            FipsUrl.meshNpub(address)?.let { npub ->
                val rest = address.substringAfter("$npub.fips")
                return shortHost(npub) + if (rest == "/") "" else rest
            }
            val rest = address.substringAfter("://")
            val shown = if (address.startsWith("https://")) rest else address
            return if (rest.indexOfFirst { it in "/?#" } == rest.length - 1) shown.dropLast(1) else shown
        }

    companion object {
        const val MAX_ADDRESS = 8192
        const val MAX_NAME = 100

        private val WEB = Regex("^(https?)://([^/?#\\\\]*)((?:[/?][^#]*)?)(#.*)?$", RegexOption.IGNORE_CASE)
        private val HOST = Regex("^([a-z0-9._-]+|\\[[0-9a-f:.]+])(?::([0-9]*))?$")

        /**
         * The address [url] is saved under, or null when it can't be saved: any other scheme, a `.fips` name that
         * isn't an npub, or no host. A name and password in the URL are left out, so none is kept on disk.
         * Read by hand, as `java.net.URI` refuses characters a WebView leaves in a web address, such as `|`.
         */
        fun addressFor(url: String): String? {
            if (url.length > MAX_ADDRESS || url.any { it.isWhitespace() || it.isISOControl() }) return null
            val parts = WEB.find(url) ?: return null
            val scheme = parts.groupValues[1].lowercase()
            val (host, portText) = HOST.find(parts.groupValues[2].substringAfterLast('@').lowercase())?.destructured ?: return null
            if (FipsUrl.isFipsHost(host)) return FipsUrl.siteUrl(url)
            val port = if (portText.isEmpty()) null else portText.toIntOrNull()?.takeIf { it in 1..65535 } ?: return null
            val shownPort = if (port == null || port == (if (scheme == "https") 443 else 80)) "" else ":$port"
            val rest = parts.groupValues[3].let { if (it.startsWith("/")) it else "/$it" } + parts.groupValues[4]
            return "$scheme://$host$shownPort$rest".takeIf { it.length <= MAX_ADDRESS }
        }

        /** One line of readable text. The page picks its own title, so line breaks, control characters and marks that turn text around go. */
        fun cleanName(text: String): String {
            val out = StringBuilder()
            text.codePoints().limit(MAX_NAME * 8L).forEach { c ->
                when {
                    c in 0x202A..0x202E || c in 0x2066..0x2069 || c == 0x200E || c == 0x200F || c == 0x061C -> {}
                    Character.isISOControl(c) || Character.getType(c) == Character.SURROGATE.toInt() -> out.append(' ')
                    else -> out.appendCodePoint(c)
                }
            }
            val words = out.split(Regex("[\\s\\p{Z}]+")).filter { it.isNotEmpty() }.joinToString(" ")
            val name = firstCharacters(words, MAX_NAME).trim()
            return if (name.codePoints().anyMatch(::isSeen)) name else ""
        }

        /** The first [n] characters as the reader sees them, so an emoji is never cut in half. */
        private fun firstCharacters(text: String, n: Int): String {
            val at = BreakIterator.getCharacterInstance().apply { setText(text) }
            val end = at.next(n)
            return if (end == BreakIterator.DONE) text else text.substring(0, end)
        }

        /** False for what draws nothing: spaces, joiners, fillers and variation selectors. */
        private fun isSeen(c: Int): Boolean = !Character.isWhitespace(c) && !Character.isSpaceChar(c) &&
            Character.getType(c) != Character.FORMAT.toInt() && c !in 0xFE00..0xFE0F &&
            c !in 0xE0100..0xE01EF && c !in setOf(0x034F, 0x115F, 0x1160, 0x3164, 0xFFA0)

        /**
         * What the name field starts with: the page's title, else its host. The browser's own pages ("Can't reach
         * this site") are not a title, nor is the address a WebView gives for a page without one.
         */
        fun suggestedName(title: String?, address: String): String {
            val name = cleanName(title.orEmpty())
            val isAddress = address.trimEnd('/').let { name.trimEnd('/').equals(it, true) || name.trimEnd('/').equals(it.substringAfter("://"), true) }
            return if (name.isEmpty() || isAddress || MeshPage.isOwnTitle(name)) fallbackName(address) else name
        }

        fun fallbackName(address: String): String =
            FipsUrl.meshNpub(address)?.let(::shortHost)
                ?: address.substringAfter("://").takeWhile { it !in "/?#" }.replace(Regex(":[0-9]+$"), "")

        private fun shortHost(npub: String) = "${npub.take(10)}…${npub.takeLast(6)}.fips"
    }
}
