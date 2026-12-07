package com.nostrvault.data.model.groups

import java.io.ByteArrayOutputStream
import java.net.URLDecoder
import java.net.URLEncoder

/**
 * The links a group travels as (one-tap Join part 1,
 * RESEARCH/NV_ONE_TAP_JOIN_2026_12_04.md §2), and the parser that reads them
 * back from anything pasted, shared or tapped:
 *
 * - `https://nostrvault.app/g/<naddr>[?code=…]`: the public link, first in
 *   every share (it works without the app and unfurls in chats).
 * - `nostrvault://group?ref=<naddr or host'id>[&code=…]`: the app link.
 * - `nostr:naddr1…` of a kind 39000, a bare naddr, or NIP-29's `host'id`.
 *
 * A link names the group by an naddr (kind 39000, the group id as `d`, the
 * group relay as its one relay hint, the relay's own key as author) only when
 * that key is known: nostr-tools refuses an naddr without an author ("missing
 * TLV 2"). Otherwise it carries `host'id`, percent-encoded (agreed with Tom,
 * web #3032). A ref read from
 * any of these still goes through [GroupRef.parse] with its refusals; nothing
 * here trusts the text. Pure, so JVM tests run it. Web twin: net/group-admin.js.
 */
object GroupLink {
    const val WEB_HOST = "nostrvault.app"
    /** Longer than any code a relay hands out; a longer one is not a code. */
    const val MAX_CODE_LENGTH = 64

    /** What a link or pasted invite names: the group (as text for [GroupRef.parse]) and its invite code, if any. */
    data class Invite(val ref: String, val code: String?)

    /** [ref] as an `naddr1…` of its kind 39000. [relayKey]: the relay's 64-hex key, when known. */
    fun naddr(ref: GroupRef, relayKey: String? = null): String {
        val out = ByteArrayOutputStream()
        fun tlv(type: Int, bytes: ByteArray) {
            out.write(type); out.write(bytes.size); out.write(bytes)
        }
        tlv(0, ref.groupId.toByteArray(Charsets.UTF_8))
        tlv(1, ref.relayUrl.toByteArray(Charsets.UTF_8))
        relayKey?.takeIf { GroupWireEvent.isHex64(it) }?.let { tlv(2, hex(it)) }
        val k = GroupKinds.METADATA
        tlv(3, byteArrayOf((k ushr 24).toByte(), (k ushr 16).toByte(), (k ushr 8).toByte(), k.toByte()))
        return Bech32Tlv.encode("naddr", out.toByteArray())
    }

    /** How a link names [ref]: its naddr when the relay's key is known, else [GroupRef.shareId]. */
    fun linkRef(ref: GroupRef, relayKey: String? = null): String =
        if (relayKey != null && GroupWireEvent.isHex64(relayKey)) naddr(ref, relayKey) else ref.shareId

    /** The public link: `https://nostrvault.app/g/<naddr or host%27id>`, plus `?code=` for an admin's invite. */
    fun webLink(ref: GroupRef, relayKey: String? = null, code: String? = null): String =
        "https://$WEB_HOST/g/${enc(linkRef(ref, relayKey))}" + (code.clean()?.let { "?code=${enc(it)}" } ?: "")

    /** The app link: `nostrvault://group?ref=<naddr or host%27id>`, plus `&code=`. */
    fun appLink(ref: GroupRef, relayKey: String? = null, code: String? = null): String =
        "nostrvault://group?ref=${enc(linkRef(ref, relayKey))}" + (code.clean()?.let { "&code=${enc(it)}" } ?: "")

    /**
     * What Share group (any member) and Share invite (an admin, with [code])
     * send: the https link first, then the app link, the `host'id` to type in,
     * and the code on its own line.
     */
    fun shareText(name: String, ref: GroupRef, relayKey: String? = null, code: String? = null): String = buildString {
        append("Join “").append(name).append("” on Nostr Vault:\n")
        append(webLink(ref, relayKey, code)).append('\n')
        append(appLink(ref, relayKey, code)).append('\n')
        append(ref.shareId)
        code.clean()?.let { append("\nInvite code: ").append(it) }
    }

    /**
     * A `/g/` link: `http(s)://(www.)nostrvault.app/g/<naddr or host'id>[?code=…]`,
     * the `'` encoded or not. Null for any other address. The ref is returned
     * as text; [GroupRef.parse] decides whether it is a group.
     */
    fun fromWebLink(raw: String): Invite? {
        val s = raw.trim()
        val rest = listOf("https://", "http://").firstOrNull { s.startsWith(it, ignoreCase = true) }
            ?.let { s.substring(it.length) } ?: return null
        val host = rest.substringBefore('/').lowercase()
        if (host != WEB_HOST && host != "www.$WEB_HOST") return null
        val path = rest.substringAfter('/', "").substringBefore('#')
        val segments = path.substringBefore('?').split('/').filter { it.isNotEmpty() }
        if (segments.size != 2 || segments[0] != "g") return null
        val ref = runCatching { URLDecoder.decode(segments[1].replace("+", "%2B"), "UTF-8") }.getOrNull()?.let(::bareRef) ?: return null
        return Invite(ref, query(path.substringAfter('?', ""), "code").clean())
    }

    /** `nostrvault://group?ref=…&code=…`; null for anything else, or a link without a ref. */
    fun fromAppLink(raw: String): Invite? {
        val s = raw.trim()
        if (!s.startsWith("nostrvault://group", ignoreCase = true)) return null
        val tail = s.substring("nostrvault://group".length)
        if (tail.isNotEmpty() && tail[0] != '?' && tail[0] != '/') return null
        val q = tail.trimStart('/').substringAfter('?', "")
        val ref = query(q, "ref")?.trim()?.takeIf { it.isNotEmpty() } ?: return null
        return Invite(ref, query(q, "code").clean())
    }

    /**
     * Whatever was pasted into Join a group: one link or address, or a whole
     * shared invite over several lines (Android, Apple and web shapes alike).
     * The first line that names a group wins; the code comes from that link,
     * else from an `Invite code:` line. Null when no line names a group.
     */
    fun parseInvite(text: String): Invite? {
        val lines = text.lines().map { it.trim() }.filter { it.isNotEmpty() }
        var found: Invite? = null
        var codeLine: String? = null
        for (line in lines) {
            val lower = line.lowercase()
            if (lower.startsWith("invite code:")) {
                if (codeLine == null) codeLine = line.substringAfter(':').clean()
                continue
            }
            if (found != null) continue
            // "Group: host'id" in the older Android invite.
            val value = if (lower.startsWith("group:")) line.substringAfter(':').trim() else line
            found = fromWebLink(value) ?: fromAppLink(value) ?: bareRef(value)?.let { Invite(it, null) }
        }
        val group = found ?: return null
        return if (group.code == null && codeLine != null) group.copy(code = codeLine) else group
    }

    /** A line that is just an naddr (`nostr:` allowed) or a `host'id`. */
    private fun bareRef(line: String): String? {
        if (line.any { it.isWhitespace() }) return null
        val v = line.removePrefix("nostr:").removePrefix("NOSTR:")
        if (v.startsWith("naddr1", ignoreCase = true)) return v.lowercase()
        val parts = v.split('\'')
        return if (parts.size == 2 && parts[0].isNotEmpty() && parts[1].isNotEmpty()) v else null
    }

    private fun query(q: String, name: String): String? =
        q.split('&').firstOrNull { it.startsWith("$name=") }?.removePrefix("$name=")
            ?.let { runCatching { URLDecoder.decode(it, "UTF-8") }.getOrNull() }

    private fun String?.clean(): String? = this?.trim()?.takeIf { it.isNotEmpty() && it.length <= MAX_CODE_LENGTH && it.none(Char::isWhitespace) }

    private fun enc(s: String) = URLEncoder.encode(s, "UTF-8")

    private fun hex(s: String): ByteArray = ByteArray(s.length / 2) { s.substring(it * 2, it * 2 + 2).toInt(16).toByte() }
}
