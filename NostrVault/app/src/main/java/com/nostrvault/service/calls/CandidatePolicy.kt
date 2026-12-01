package com.nostrvault.service.calls

/**
 * What of our own network may leave this phone during a call (Logen, 26ee9eed): no TURN ever, no
 * candidate before Accept ([CallStateMachine] holds them), and no home-network (LAN) address ever.
 *
 * - `host` candidates are dropped: they are this phone's own interface addresses (Wi-Fi LAN, mDNS
 *   `.local` names, IPv6 interface addresses).
 * - `relay` candidates are dropped: there is no TURN server, and a relay candidate would mean one.
 * - `srflx` (the address a STUN server saw) is kept only when that address is public, and
 *   their `raddr`/`rport` (the LAN address behind the NAT) are blanked to `0.0.0.0 0`.
 * - SDP we send carries no candidate lines at all, and its `c=` / `a=rtcp` addresses are zeroed.
 *
 * Twin of web `src/net/calls/rtc.js` (host drop) and Apple `CallMedia.swift`.
 */
object CandidatePolicy {

    /** [c] as it may be sent, or null when it must not leave this phone. */
    fun outgoing(c: IceCandidate): IceCandidate? {
        val line = c.candidate.trim()
        if (line.isEmpty()) return null
        val parts = line.removePrefix("a=").split(' ').filter { it.isNotEmpty() }
        // candidate:<foundation> <component> <transport> <priority> <address> <port> typ <type> ...
        if (parts.size < 8 || !parts[0].startsWith("candidate:")) return null
        val typIndex = parts.indexOf("typ")
        if (typIndex < 0 || typIndex + 1 >= parts.size) return null
        when (parts[typIndex + 1]) {
            "srflx" -> Unit // prflx only comes from the peer's checks: never sent (as web)
            else -> return null // host, relay, anything unknown
        }
        if (!isPublicAddress(parts[4])) return null
        val out = parts.toMutableList()
        val raddr = out.indexOf("raddr")
        if (raddr >= 0 && raddr + 1 < out.size) out[raddr + 1] = "0.0.0.0"
        val rport = out.indexOf("rport")
        if (rport >= 0 && rport + 1 < out.size) out[rport + 1] = "0"
        return c.copy(candidate = out.joinToString(" "))
    }

    /**
     * SDP as it may be sent: no `a=candidate` / `a=end-of-candidates` lines (candidates go one by one,
     * after Accept, through [outgoing]), and every connection address zeroed.
     */
    fun outgoingSdp(sdp: String): String {
        val eol = if (sdp.contains("\r\n")) "\r\n" else "\n"
        return sdp.split(eol).filterNot { it.startsWith("a=candidate:") || it.startsWith("a=end-of-candidates") }
            .map { line ->
                when {
                    line.startsWith("c=IN IP4 ") -> "c=IN IP4 0.0.0.0"
                    line.startsWith("c=IN IP6 ") -> "c=IN IP6 ::"
                    line.startsWith("a=rtcp:") && line.contains(" IN IP4 ") -> line.substringBefore(" IN IP4 ") + " IN IP4 0.0.0.0"
                    line.startsWith("a=rtcp:") && line.contains(" IN IP6 ") -> line.substringBefore(" IN IP6 ") + " IN IP6 ::"
                    else -> line
                }
            }.joinToString(eol)
    }

    /** True for a literal public IPv4/IPv6 address. Names (mDNS `.local`) and every private range are false. */
    fun isPublicAddress(address: String): Boolean {
        val a = address.trim().removePrefix("[").removeSuffix("]")
        parseV4(a)?.let { return isPublicV4(it) }
        if (!a.contains(':')) return false // a name, not an address
        val lower = a.lowercase()
        if (lower == "::" || lower == "::1") return false
        // IPv4-mapped (::ffff:a.b.c.d) follows the IPv4 rules.
        if (lower.startsWith("::ffff:")) return parseV4(lower.removePrefix("::ffff:"))?.let(::isPublicV4) ?: false
        val first = lower.substringBefore(':').ifEmpty { "0" }.toIntOrNull(16) ?: return false
        return when {
            first and 0xfe00 == 0xfc00 -> false // fc00::/7 unique local
            first and 0xffc0 == 0xfe80 -> false // fe80::/10 link local
            first and 0xff00 == 0xff00 -> false // multicast
            first and 0xe000 == 0x2000 -> true // 2000::/3 global unicast
            else -> false
        }
    }

    private fun parseV4(a: String): IntArray? {
        val p = a.split('.')
        if (p.size != 4) return null
        val n = p.map { it.toIntOrNull() ?: return null }
        if (n.any { it !in 0..255 }) return null
        return n.toIntArray()
    }

    private fun isPublicV4(n: IntArray): Boolean = when {
        n[0] == 0 || n[0] == 10 || n[0] == 127 || n[0] >= 224 -> false
        n[0] == 100 && n[1] in 64..127 -> false // carrier NAT
        n[0] == 169 && n[1] == 254 -> false
        n[0] == 172 && n[1] in 16..31 -> false
        n[0] == 192 && n[1] == 168 -> false
        n[0] == 192 && n[1] == 0 && n[2] in setOf(0, 2) -> false
        n[0] == 198 && n[1] in 18..19 -> false
        n[0] == 198 && n[1] == 51 && n[2] == 100 -> false
        n[0] == 203 && n[1] == 0 && n[2] == 113 -> false
        else -> true
    }
}
