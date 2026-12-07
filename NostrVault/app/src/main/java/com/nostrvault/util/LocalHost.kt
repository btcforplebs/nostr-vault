package com.nostrvault.util

/**
 * Hosts that are this device or its local network, however they are spelled.
 * One check for every place that dials a relay someone else named (a group
 * link, a 10009 entry, an inbox list), so a trailing dot, an IPv4-mapped IPv6
 * address or another loopback address can't slip past a literal-string match.
 * Web twin: web-vault group-ref.js `isLoopbackHost`.
 */
object LocalHost {
    /** [raw] lowercased, without IPv6 brackets or a trailing dot. */
    fun normalize(raw: String): String =
        raw.trim().lowercase().removePrefix("[").removeSuffix("]").trimEnd('.')

    /** This device: 127/8, localhost (and `*.localhost`), 0.0.0.0, `::`, `::1` and IPv4-mapped loopback. */
    fun isLoopback(raw: String): Boolean {
        val h = normalize(raw)
        if (h == "localhost" || h.endsWith(".localhost") || h == "::" || h == "::1") return true
        if (Regex("^0*:0*:0*:0*:0*:0*:0*:0*1$").matches(h) || Regex("^0*:0*:0*:0*:0*:0*:0*:0*$").matches(h)) return true
        val v4 = ipv4(h) ?: mappedIpv4(h) ?: return false
        return v4[0] == 127 || v4.all { it == 0 }
    }

    /**
     * Loopback, or a private, link-local, carrier-grade NAT or mDNS (`.local`)
     * host: 10/8, 172.16/12, 192.168/16, 169.254/16, 100.64/10, fc00::/7, fe80::/10.
     */
    fun isLocal(raw: String): Boolean {
        if (isLoopback(raw)) return true
        val h = normalize(raw)
        if (h.endsWith(".local") || h.endsWith(".internal")) return true
        if (h.contains(':') && mappedIpv4(h) == null) {
            val first = h.substringBefore(':').toIntOrNull(16) ?: return false
            return first in 0xfc00..0xfdff || first in 0xfe80..0xfebf
        }
        val v4 = ipv4(h) ?: mappedIpv4(h) ?: return false
        val (a, b) = v4[0] to v4[1]
        return a == 10 || a == 0 || (a == 172 && b in 16..31) || (a == 192 && b == 168) ||
            (a == 169 && b == 254) || (a == 100 && b in 64..127)
    }

    private fun ipv4(h: String): List<Int>? {
        val parts = h.split('.')
        if (parts.size != 4) return null
        val n = parts.map { p -> p.toIntOrNull()?.takeIf { it in 0..255 && p.isNotEmpty() && p.all(Char::isDigit) } ?: return null }
        return n
    }

    /** `::ffff:a.b.c.d` or `::ffff:XXXX:XXXX` (how URL parsers write it) as four octets. */
    private fun mappedIpv4(h: String): List<Int>? {
        val m = Regex("^(?:0*:)*:?ffff:(.+)$").find(h) ?: return null
        val tail = m.groupValues[1]
        ipv4(tail)?.let { return it }
        val words = tail.split(':')
        if (words.size != 2) return null
        val hi = words[0].toIntOrNull(16)?.takeIf { it in 0..0xffff } ?: return null
        val lo = words[1].toIntOrNull(16)?.takeIf { it in 0..0xffff } ?: return null
        return listOf(hi shr 8, hi and 0xff, lo shr 8, lo and 0xff)
    }
}
