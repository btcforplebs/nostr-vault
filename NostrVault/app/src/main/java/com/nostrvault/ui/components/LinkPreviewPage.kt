package com.nostrvault.ui.components

import androidx.core.text.HtmlCompat
import com.nostrvault.util.findAllOnce
import java.io.Reader

/** What a link card shows of a page. */
data class OgMetadata(
    val title: String?,
    val description: String?,
    val imageUrl: String?,
    val siteName: String?,
)

/** A page's text up to its `</head>`, 32 KB at most: all a link card reads. */
internal fun readPageHead(reader: Reader): String {
    val sb = StringBuilder()
    val buf = CharArray(4096)
    var total = 0
    while (total < 32_768) { // Read max 32KB
        val n = reader.read(buf)
        if (n < 0) break
        sb.append(buf, 0, n)
        total += n
        // Stop early if we've passed </head>
        if (sb.contains("</head>", ignoreCase = true)) break
    }
    return sb.toString()
}

/** [html]'s OpenGraph values, or its Twitter ones or title. The picture's address is the page's own word: check it before use. */
internal fun parseOgMetadata(html: String): OgMetadata = OgMetadata(
    title = decodeEntities(
        extractMetaContent(html, "og:title")
            ?: extractMetaContent(html, "twitter:title")
            ?: extractHtmlTitle(html)
    ),
    description = decodeEntities(
        extractMetaContent(html, "og:description")
            ?: extractMetaContent(html, "twitter:description")
    ),
    imageUrl = extractMetaContent(html, "og:image")
        ?: extractMetaContent(html, "twitter:image"),
    siteName = decodeEntities(extractMetaContent(html, "og:site_name")),
)

/**
 * Decode the HTML character references in an OpenGraph value.
 *
 * OpenGraph values are HTML attribute contents, so they arrive encoded
 * ("Bob&#39;s blog"). The platform parser handles both named and numeric forms,
 * so there is no table to keep. It also collapses whitespace and drops any
 * stray markup, which is what a one-line preview wants anyway. Blank after
 * decoding is treated as absent rather than shown as an empty line.
 */
private fun decodeEntities(value: String?): String? {
    if (value.isNullOrBlank()) return null
    return HtmlCompat.fromHtml(value, HtmlCompat.FROM_HTML_MODE_LEGACY)
        .toString()
        .trim()
        .takeIf { it.isNotEmpty() }
}

private val META_REGEX = Regex(
    """<meta[^>]*(?:property|name)=["']([^"']+)["'][^>]*content=["']([^"']+)["']""",
    setOf(RegexOption.IGNORE_CASE, RegexOption.DOT_MATCHES_ALL),
)
private val META_REGEX_REVERSE = Regex(
    """<meta[^>]*content=["']([^"']+)["'][^>]*(?:property|name)=["']([^"']+)["']""",
    setOf(RegexOption.IGNORE_CASE, RegexOption.DOT_MATCHES_ALL),
)
private val TITLE_REGEX = Regex(
    """<title[^>]*>([^<]+)</title>""",
    RegexOption.IGNORE_CASE,
)

private fun extractMetaContent(html: String, property: String): String? {
    for (match in META_REGEX.findAllOnce(html)) {
        if (match.groupValues[1].equals(property, ignoreCase = true)) {
            return match.groupValues[2].trim().takeIf { it.isNotBlank() }
        }
    }
    for (match in META_REGEX_REVERSE.findAllOnce(html)) {
        if (match.groupValues[2].equals(property, ignoreCase = true)) {
            return match.groupValues[1].trim().takeIf { it.isNotBlank() }
        }
    }
    return null
}

private fun extractHtmlTitle(html: String): String? {
    return TITLE_REGEX.find(html)?.groupValues?.get(1)?.trim()?.takeIf { it.isNotBlank() }
}
