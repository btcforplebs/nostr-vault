package com.nostrvault.util

import okhttp3.Dns
import okhttp3.Interceptor
import java.io.IOException
import java.net.Inet6Address
import java.net.InetAddress
import java.net.UnknownHostException

/**
 * SSRF guard for fetching attacker-controlled URLs (e.g. link previews built from
 * note content).
 *
 * The app runs an on-device Nostr relay, Blossom server, and Haven bridge on
 * `https://localhost:<port>`, and may sit on a LAN. Without a
 * guard, a hostile note containing `http://127.0.0.1:<relayPort>/...` (or a public
 * URL that 302-redirects there) would make the app issue requests to its own
 * internal services or to other LAN hosts.
 *
 * Usage: validate every URL before fetching it AND after every redirect hop.
 * Fails closed — anything that can't be resolved/parsed is treated as unsafe.
 *
 * [isSafeRemoteUrl] looks the name up to check it; a fetch that looks it up
 * again can get a different answer (DNS rebinding: public the first time,
 * 127.0.0.1 the second). Fetch through [CheckedDns], which checks the very
 * addresses the connection then uses, so nothing is dialled at all;
 * [reachedPublicInterceptor] then backs it up on the socket it reached.
 */
object UrlSafety {

    /** True if [rawUrl] is an http(s) URL whose host is not internal/private. */
    fun isSafeRemoteUrl(rawUrl: String): Boolean {
        val host = try {
            val uri = java.net.URI(rawUrl)
            val scheme = uri.scheme?.lowercase()
            if (scheme != "http" && scheme != "https") return false
            uri.host ?: return false
        } catch (_: Exception) {
            return false
        }
        return !isBlockedHost(host)
    }

    /** True if [host] is loopback / link-local / private / ULA / multicast / a special name. */
    fun isBlockedHost(host: String): Boolean {
        val h = host.lowercase().trim().removeSurrounding("[", "]")
        if (h.isEmpty()) return true
        if (h == "localhost" || h.endsWith(".localhost")) return true

        return try {
            // Resolve ALL addresses; reject if ANY is internal (defends against a
            // hostname that resolves to a private IP).
            InetAddress.getAllByName(h).any { isInternalAddress(it) }
        } catch (_: Exception) {
            true // fail closed on resolution failure
        }
    }

    /** True if [addr] is loopback / link-local / private / ULA / multicast / any-local. */
    fun isInternalAddress(addr: InetAddress): Boolean = with(addr) {
        if (isLoopbackAddress || isAnyLocalAddress || isLinkLocalAddress ||
            isSiteLocalAddress || isMulticastAddress
        ) {
            return true
        }
        if (this is Inet6Address) return isInternalV6(address)
        return false
    }

    /**
     * IPv6 ranges the platform flags miss, matching Apple PrivateHostGuard and
     * web relay-gate.js. Forms that carry or tunnel to an IPv4 address are
     * refused whole: ::/96 IPv4-compatible (::7f00:1 is 127.0.0.1), 2002::/16
     * 6to4, 2001::/32 Teredo, ::ffff:0:0:0/96 SIIT, 64:ff9b:1::/48 local NAT64.
     * Also fc00::/7 ULA, fec0::/10 site-local and 2001:db8::/32 documentation.
     * ::ffff:a.b.c.d and 64:ff9b::/96 are judged by their embedded IPv4.
     */
    internal fun isInternalV6(b: ByteArray): Boolean {
        if (b.size != 16) return true
        fun u(i: Int) = b[i].toInt() and 0xFF
        fun zero(from: Int, to: Int) = (from until to).all { b[it].toInt() == 0 }
        if (zero(0, 12)) return true                                   // ::/96 (incl. :: and ::1)
        if ((u(0) and 0xFE) == 0xFC) return true                       // fc00::/7
        if (u(0) == 0xFE && (u(1) and 0xC0) == 0x80) return true       // fe80::/10
        if (u(0) == 0xFE && (u(1) and 0xC0) == 0xC0) return true       // fec0::/10
        if (u(0) == 0xFF) return true                                  // multicast
        if (u(0) == 0x20 && u(1) == 0x02) return true                  // 2002::/16 6to4
        if (u(0) == 0x20 && u(1) == 0x01 && u(2) == 0 && u(3) == 0) return true      // 2001::/32 Teredo
        if (u(0) == 0x20 && u(1) == 0x01 && u(2) == 0x0D && u(3) == 0xB8) return true // 2001:db8::/32
        if (zero(0, 8) && u(8) == 0xFF && u(9) == 0xFF && zero(10, 12)) return true  // ::ffff:0:0:0/96 SIIT
        if (u(0) == 0 && u(1) == 0x64 && u(2) == 0xFF && u(3) == 0x9B && u(4) == 0 && u(5) == 1) return true // 64:ff9b:1::/48
        val v4 = when {
            zero(0, 10) && u(10) == 0xFF && u(11) == 0xFF -> true      // ::ffff:a.b.c.d
            u(0) == 0 && u(1) == 0x64 && u(2) == 0xFF && u(3) == 0x9B && zero(4, 12) -> true // 64:ff9b::/96
            else -> false
        }
        if (v4) return isInternalAddress(InetAddress.getByAddress(b.copyOfRange(12, 16)))
        return false
    }

    /**
     * OkHttp network interceptor: refuses a hop unless the socket it actually
     * connected to is public. Checking the name first is not enough — a
     * rebinding DNS answer (public, then 127.0.0.1 with TTL 0) changes between
     * the check and the connect. Runs for every hop, redirects included.
     * No connection or no address fails closed.
     */
    fun reachedPublicInterceptor(
        isInternal: (InetAddress) -> Boolean = ::isInternalAddress,
    ): Interceptor = Interceptor { chain ->
        val addr = chain.connection()?.socket()?.inetAddress
        if (addr == null || isInternal(addr)) {
            throw IOException("Refused: ${chain.request().url.host} is not a public address")
        }
        chain.proceed(chain.request())
    }

    /**
     * An OkHttp [Dns] that looks a name up once and hands OkHttp only those
     * addresses, after refusing the lot if any is internal: the address that
     * was checked is the one connected to, so no second lookup can rebind it
     * (Tron A1 twin, 2026-12-09). `localhost` names never reach the resolver.
     * IP literals don't come here (OkHttp parses them itself), so check the URL
     * with [isSafeRemoteUrl] first as well.
     */
    class CheckedDns(
        private val resolve: (String) -> List<InetAddress> = { InetAddress.getAllByName(it).toList() },
    ) : Dns {
        override fun lookup(hostname: String): List<InetAddress> {
            val h = hostname.lowercase().trim().trimEnd('.')
            if (h.isEmpty() || h == "localhost" || h.endsWith(".localhost")) throw UnknownHostException("Refused: $hostname")
            val addresses = try {
                resolve(hostname)
            } catch (e: UnknownHostException) {
                throw e
            } catch (e: Exception) {
                throw UnknownHostException("$hostname: ${e.message}")
            }
            if (addresses.isEmpty() || addresses.any { isInternalAddress(it) }) {
                throw UnknownHostException("Refused: $hostname is not a public address")
            }
            return addresses
        }
    }
}
