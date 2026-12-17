package com.nostrvault.fips

import java.net.Inet6Address
import java.net.InetAddress
import java.net.URLDecoder

/**
 * FIPS signer links (Meshign, Amber FIPS): a bunker link with `fips=<node npub>`
 * and `fips_port=` / `fips_addr=` instead of a relay. The parse is master's
 * (PLANS/MESHIGN_FIPS_LOGIN_SPEC_2026_12_17.md §1.1, fips-signer-kit vectors);
 * the mesh route that signs in with one is not in this build (master only).
 *
 * So this build refuses every link that names a FIPS part, before Go sees it:
 * Go would otherwise dial the link's own `relay=`, and a FIPS signer is never
 * reached through a relay. The message says a newer build is needed, not that
 * the link is broken.
 */
object FipsSignerLink {
    /** The parts of a FIPS link. */
    data class Link(val signerPubkey: String, val node: String, val addrs: List<String>, val port: Int = 80)

    /** Shown when a FIPS link is used in this build. */
    const val NEEDS_NEWER_BUILD =
        "This signer link connects through FIPS, which needs the newer Nostr Vault build. " +
            "This build signs in with relay signer links (Amber, nsec.app). Nothing was sent to a relay."

    // ── Pure: parse (unit tested, same as master) ────────────────────────

    /** A FIPS link's parts, or null when [uri] is not one. */
    fun parse(uri: String): Link? {
        val text = uri.trim().let { if (it.startsWith("bunker:") && !it.startsWith("bunker://")) "bunker://" + it.removePrefix("bunker:") else it }
        if (!text.startsWith("bunker://")) return null
        val body = text.removePrefix("bunker://")
        val pubkey = body.substringBefore("?").trimEnd('/').lowercase()
        if (pubkey.length != 64 || !pubkey.all { it in '0'..'9' || it in 'a'..'f' }) return null
        // A bad escape (`%zz`) in pasted text is "not a FIPS link", not a crash.
        val params = try { query(body.substringAfter("?", "")) } catch (_: IllegalArgumentException) { return null }
        // fips, fips_port or secret given twice is a broken link, never first-wins (login spec §1.1, kit vectors).
        if (listOf("fips", "fips_port", "secret").any { k -> params.count { it.first == k } > 1 }) return null
        val node = params.firstOrNull { it.first == "fips" }?.second?.trim().orEmpty()
        if (node.isEmpty() || !isNpub(node)) return null
        val addrs = params.filter { it.first == "fips_addr" }.map { it.second.trim() }
        // Each address is dialed over UDP, so whoever wrote the link would
        // choose where this device sends packets. Only a few private or mesh
        // IPs; one that is not makes the whole link broken (Tron's Clave FIPS
        // audit N1).
        if (addrs.size > MAX_FIPS_ADDRS || !addrs.all(::isMeshHostPort)) return null
        val rawPort = params.firstOrNull { it.first == "fips_port" }?.second
        // A port that is there but bad is a broken link, not port 80.
        val port = rawPort?.let { r -> r.trim().takeIf { t -> t.all { it in '0'..'9' } }?.toIntOrNull()?.takeIf { it in 1..65535 } ?: return null }
        // Neither an address nor a port: not a link either form knows how to
        // dial. (A port-only link is routed by npub through the public seeds;
        // the signer is never looked up through Nostr, Tron #3816 item 1.)
        if (addrs.isEmpty() && port == null) return null
        return Link(pubkey, node, addrs, port ?: 80)
    }

    /** The most `fips_addr` entries a link may carry. */
    const val MAX_FIPS_ADDRS = 4

    /**
     * `ip:port` (IPv6 as `[ip]:port`) with a port 1-65535 and an IP that stays
     * off the internet: 10/8, 172.16/12, 192.168/16, 100.64/10 (carrier NAT,
     * Tailscale), or IPv6 fc00::/7 (which holds the FIPS mesh's fd::/8). No DNS
     * names, no public, loopback or link-local addresses. Twin of Apple's
     * `BunkerURI.isMeshHostPort`.
     */
    fun isMeshHostPort(s: String): Boolean {
        val colon = s.lastIndexOf(':')
        if (colon <= 0) return false
        val portText = s.substring(colon + 1)
        if (portText.isEmpty() || !portText.all { it in '0'..'9' }) return false
        val port = portText.toIntOrNull() ?: return false
        if (port !in 1..65535) return false
        val host = s.substring(0, colon)
        if (host.startsWith("[") && host.endsWith("]")) {
            val v6 = host.substring(1, host.length - 1)
            // Literal only: hex and colons, no zone, no embedded IPv4.
            // InetAddress never looks up a string with ':' in it.
            // A ':' is required too: "dead" alone is all hex but would be looked up as a name.
            if (':' !in v6 || !v6.all { it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F' || it == ':' }) return false
            val a = runCatching { InetAddress.getByName(v6) }.getOrNull() as? Inet6Address ?: return false
            return a.address[0].toInt() and 0xfe == 0xfc
        }
        val parts = host.split('.')
        if (parts.size != 4) return false
        // Dotted decimal as written by the signer, no leading zeros (010.x).
        val b = parts.map { p -> p.toIntOrNull()?.takeIf { it in 0..255 && it.toString() == p } ?: return false }
        return b[0] == 10 ||
            (b[0] == 172 && b[1] and 0xf0 == 16) ||
            (b[0] == 192 && b[1] == 168) ||
            (b[0] == 100 && b[1] and 0xc0 == 64)
    }

    /**
     * Whether [uri] names a FIPS part at all (`fips`, `fips_addr`,
     * `fips_port`), parseable or not. One that does but fails [parse] is a
     * broken FIPS link: refused, never sent on to Go, whose `relay=` it may
     * still carry (Tron's Clave FIPS audit N6).
     */
    fun namesFips(uri: String): Boolean =
        uri.trim().takeIf { it.startsWith("bunker:", ignoreCase = true) }.orEmpty().substringAfter("?", "").split("&").any { part ->
            val raw = part.substringBefore("=")
            val key = runCatching { URLDecoder.decode(raw, "UTF-8") }.getOrDefault(raw).trim().lowercase()
            key == "fips" || key == "fips_addr" || key == "fips_port"
        }

    private fun isNpub(s: String): Boolean =
        s.length == 63 && s.startsWith("npub1") && s.drop(5).all { it in "023456789acdefghjklmnpqrstuvwxyz" }

    private fun query(q: String): List<Pair<String, String>> =
        q.split("&").filter { it.isNotEmpty() }.map {
            val k = URLDecoder.decode(it.substringBefore("="), "UTF-8").trim().lowercase()
            val v = URLDecoder.decode(it.substringAfter("=", ""), "UTF-8")
            k to v
        }
}
