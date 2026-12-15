package com.nostrvault.data.model

import com.nostrvault.util.UrlSafety
import java.net.InetAddress
import java.net.URI
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction
import java.text.BreakIterator

/**
 * Emoji reactions inside a group voice room, as NIP-29 "Reactions in AV
 * spaces" puts them (nostr-protocol/nips#2583, staab's rules): one reliable
 * LiveKit data message to the whole room on topic `nostr.reaction`, nothing
 * signed or stored, at most 4096 bytes. Not a text stream: any participant
 * could hold every receiver on an endless stream; a data message is one
 * size-limited packet. No other topic is read or sent.
 *
 * Payload (fiatjaf, Logen 4ead07d2): plain UTF-8 and nothing else, either
 * the unicode emoji itself or one https URL of a custom emoji image. No
 * JSON, no `t`, no shortcode.
 * No nonce: LiveKit delivers each packet once. The sender is the pubkey in
 * the first 64 characters of the packet's LiveKit identity, never the
 * payload; a packet with no participant identity is dropped. Pure; [com.nostrvault.service.groups.GroupVoiceService] sends
 * and receives.
 */
object ReactionWire {
    const val TOPIC = "nostr.reaction"

    /** The NIP's cap on one reaction packet, in UTF-8 bytes. */
    const val MAX_BYTES = 4_096
    const val URL_MAX = 1_024
    /** `e`: one emoji of at most 32 UTF-16 code units. */
    const val EMOJI_MAX = 32

    private const val URL_PREFIX = "https://"

    /** One reaction off the wire: an emoji, or [image] with [emoji] = `:<label>:` (its file name). */
    data class Reaction(val emoji: String, val image: String? = null)

    /**
     * Code points with the Unicode `Emoji` or `Emoji_Component` property, plus
     * U+200D (ZWJ) and U+FE0F (VS16), as inclusive [start, end] pairs.
     * Generated from JDK 21 Character.isEmoji / isEmojiComponent (Unicode 15).
     */
    private val EMOJI_RANGES = intArrayOf(
        0x23, 0x23, 0x2A, 0x2A, 0x30, 0x39, 0xA9, 0xA9, 0xAE, 0xAE, 0x200D, 0x200D,
        0x203C, 0x203C, 0x2049, 0x2049, 0x20E3, 0x20E3, 0x2122, 0x2122, 0x2139, 0x2139, 0x2194, 0x2199,
        0x21A9, 0x21AA, 0x231A, 0x231B, 0x2328, 0x2328, 0x23CF, 0x23CF, 0x23E9, 0x23F3, 0x23F8, 0x23FA,
        0x24C2, 0x24C2, 0x25AA, 0x25AB, 0x25B6, 0x25B6, 0x25C0, 0x25C0, 0x25FB, 0x25FE, 0x2600, 0x2604,
        0x260E, 0x260E, 0x2611, 0x2611, 0x2614, 0x2615, 0x2618, 0x2618, 0x261D, 0x261D, 0x2620, 0x2620,
        0x2622, 0x2623, 0x2626, 0x2626, 0x262A, 0x262A, 0x262E, 0x262F, 0x2638, 0x263A, 0x2640, 0x2640,
        0x2642, 0x2642, 0x2648, 0x2653, 0x265F, 0x2660, 0x2663, 0x2663, 0x2665, 0x2666, 0x2668, 0x2668,
        0x267B, 0x267B, 0x267E, 0x267F, 0x2692, 0x2697, 0x2699, 0x2699, 0x269B, 0x269C, 0x26A0, 0x26A1,
        0x26A7, 0x26A7, 0x26AA, 0x26AB, 0x26B0, 0x26B1, 0x26BD, 0x26BE, 0x26C4, 0x26C5, 0x26C8, 0x26C8,
        0x26CE, 0x26CF, 0x26D1, 0x26D1, 0x26D3, 0x26D4, 0x26E9, 0x26EA, 0x26F0, 0x26F5, 0x26F7, 0x26FA,
        0x26FD, 0x26FD, 0x2702, 0x2702, 0x2705, 0x2705, 0x2708, 0x270D, 0x270F, 0x270F, 0x2712, 0x2712,
        0x2714, 0x2714, 0x2716, 0x2716, 0x271D, 0x271D, 0x2721, 0x2721, 0x2728, 0x2728, 0x2733, 0x2734,
        0x2744, 0x2744, 0x2747, 0x2747, 0x274C, 0x274C, 0x274E, 0x274E, 0x2753, 0x2755, 0x2757, 0x2757,
        0x2763, 0x2764, 0x2795, 0x2797, 0x27A1, 0x27A1, 0x27B0, 0x27B0, 0x27BF, 0x27BF, 0x2934, 0x2935,
        0x2B05, 0x2B07, 0x2B1B, 0x2B1C, 0x2B50, 0x2B50, 0x2B55, 0x2B55, 0x3030, 0x3030, 0x303D, 0x303D,
        0x3297, 0x3297, 0x3299, 0x3299, 0xFE0F, 0xFE0F, 0x1F004, 0x1F004, 0x1F0CF, 0x1F0CF, 0x1F170, 0x1F171,
        0x1F17E, 0x1F17F, 0x1F18E, 0x1F18E, 0x1F191, 0x1F19A, 0x1F1E6, 0x1F1FF, 0x1F201, 0x1F202, 0x1F21A, 0x1F21A,
        0x1F22F, 0x1F22F, 0x1F232, 0x1F23A, 0x1F250, 0x1F251, 0x1F300, 0x1F321, 0x1F324, 0x1F393, 0x1F396, 0x1F397,
        0x1F399, 0x1F39B, 0x1F39E, 0x1F3F0, 0x1F3F3, 0x1F3F5, 0x1F3F7, 0x1F4FD, 0x1F4FF, 0x1F53D, 0x1F549, 0x1F54E,
        0x1F550, 0x1F567, 0x1F56F, 0x1F570, 0x1F573, 0x1F57A, 0x1F587, 0x1F587, 0x1F58A, 0x1F58D, 0x1F590, 0x1F590,
        0x1F595, 0x1F596, 0x1F5A4, 0x1F5A5, 0x1F5A8, 0x1F5A8, 0x1F5B1, 0x1F5B2, 0x1F5BC, 0x1F5BC, 0x1F5C2, 0x1F5C4,
        0x1F5D1, 0x1F5D3, 0x1F5DC, 0x1F5DE, 0x1F5E1, 0x1F5E1, 0x1F5E3, 0x1F5E3, 0x1F5E8, 0x1F5E8, 0x1F5EF, 0x1F5EF,
        0x1F5F3, 0x1F5F3, 0x1F5FA, 0x1F64F, 0x1F680, 0x1F6C5, 0x1F6CB, 0x1F6D2, 0x1F6D5, 0x1F6D7, 0x1F6DC, 0x1F6E5,
        0x1F6E9, 0x1F6E9, 0x1F6EB, 0x1F6EC, 0x1F6F0, 0x1F6F0, 0x1F6F3, 0x1F6FC, 0x1F7E0, 0x1F7EB, 0x1F7F0, 0x1F7F0,
        0x1F90C, 0x1F93A, 0x1F93C, 0x1F945, 0x1F947, 0x1F9FF, 0x1FA70, 0x1FA7C, 0x1FA80, 0x1FA88, 0x1FA90, 0x1FABD,
        0x1FABF, 0x1FAC5, 0x1FACE, 0x1FADB, 0x1FAE0, 0x1FAE8, 0x1FAF0, 0x1FAF8, 0xE0020, 0xE007F
    )

    private fun emojiCodePoint(cp: Int): Boolean {
        var lo = 0
        var hi = EMOJI_RANGES.size / 2 - 1
        while (lo <= hi) {
            val mid = (lo + hi) ushr 1
            val start = EMOJI_RANGES[mid * 2]
            val end = EMOJI_RANGES[mid * 2 + 1]
            when {
                cp < start -> hi = mid - 1
                cp > end -> lo = mid + 1
                else -> return true
            }
        }
        return false
    }

    /**
     * [s] when it is one emoji by the NIP: one grapheme of at most 32 UTF-16
     * units, made only of Emoji / Emoji_Component code points, ZWJ and VS16.
     * ❤️, flags, keycaps and ZWJ sequences pass; plain "1", "#" and "*"
     * (Emoji code points too) fail, as nothing but ASCII, ZWJ and VS16. Else "".
     */
    fun emoji(s: String?): String {
        if (s.isNullOrEmpty() || s.length > EMOJI_MAX) return ""
        var i = 0
        var symbol = false
        while (i < s.length) {
            val cp = s.codePointAt(i)
            if (!emojiCodePoint(cp)) return ""
            if (cp >= 0x80 && cp != 0x200D && cp != 0xFE0F) symbol = true
            i += Character.charCount(cp)
        }
        if (!symbol) return ""
        val it = BreakIterator.getCharacterInstance().apply { setText(s) }
        it.first()
        return if (it.next() == s.length) s else ""
    }

    /**
     * [url] when it may be drawn as a custom emoji image: an https link of at
     * most 1024 characters, with a host out on the web. localhost, `.local`,
     * single-label names and IP literals that are loopback, LAN, link-local,
     * ULA or multicast are refused (a room member could otherwise make every
     * receiver fetch from its own device or LAN). No DNS lookup here. Else null.
     */
    fun imageUrl(url: String?): String? {
        if (url == null || url.length > URL_MAX || !url.startsWith(URL_PREFIX)) return null
        if (url.any { it.isWhitespace() || it.isISOControl() }) return null
        val uri = runCatching { URI(url) }.getOrNull() ?: return null
        if (!uri.scheme.equals("https", ignoreCase = true) || uri.userInfo != null) return null
        val host = uri.host?.lowercase()?.removeSurrounding("[", "]")?.trimEnd('.') ?: return null
        if (!outsideWeb(host)) return null
        return url
    }

    private val IPV4 = Regex("^\\d{1,3}(\\.\\d{1,3}){3}$")

    private fun outsideWeb(host: String): Boolean {
        if (host.isEmpty() || host == "localhost" || host.endsWith(".localhost") || host.endsWith(".local")) return false
        if (host.contains(':')) {
            if (host.contains('%')) return false
        } else if (host.substringAfterLast('.').all { it.isDigit() }) {
            // No TLD is all digits: only a real a.b.c.d literal, never 127.1 or 2130706433 shorthands.
            if (!IPV4.matches(host) || host.split('.').any { it.toInt() > 255 }) return false
        } else {
            return host.contains('.')
        }
        // An IP literal: getByName parses it without a lookup.
        val addr = runCatching { InetAddress.getByName(host) }.getOrNull() ?: return false
        return !UrlSafety.isInternalAddress(addr)
    }

    /** The `nostr.reaction` payload: the emoji itself, or the custom emoji's https URL, as plain UTF-8. Null when it isn't one. */
    fun encode(emoji: String, imageUrl: String? = null): ByteArray? {
        val text = if (imageUrl != null) imageUrl(imageUrl) ?: return null else emoji(emoji).ifEmpty { return null }
        return text.toByteArray(Charsets.UTF_8).takeIf { it.size <= MAX_BYTES }
    }

    /**
     * A received packet's reaction, or null: another topic, over 4096 bytes,
     * not UTF-8, or neither one emoji nor an https URL that may be drawn
     * ([imageUrl]). A payload starting with `https://` is always a URL.
     */
    fun decode(payload: ByteArray?, topic: String?): Reaction? {
        if (topic != TOPIC || payload == null || payload.size > MAX_BYTES) return null
        val text = try {
            Charsets.UTF_8.newDecoder()
                .onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT)
                .decode(ByteBuffer.wrap(payload)).toString()
        } catch (_: CharacterCodingException) {
            return null
        }
        if (text.startsWith(URL_PREFIX)) {
            val url = imageUrl(text) ?: return null
            return Reaction(":${label(url)}:", url)
        }
        return emoji(text).ifEmpty { null }?.let { Reaction(it) }
    }

    /** A name to show for a custom emoji image that won't load: its file name, else "emoji". */
    fun label(url: String): String {
        val file = runCatching { URI(url).path }.getOrNull().orEmpty().substringAfterLast('/').substringBeforeLast('.')
        val clean = file.filter { it.isLetterOrDigit() && it.code < 0x80 || it == '_' || it == '-' }.take(64)
        return clean.ifEmpty { "emoji" }
    }
}
