package com.nostrvault.fips

import android.util.Log
import java.net.Inet6Address
import java.net.InetAddress
import java.net.URLDecoder
import java.net.URLEncoder

/**
 * Sign-in to a FIPS-only NIP-46 signer (Clave FIPS): a bunker link with
 * `fips=<node npub>` instead of a relay, and either `fips_port=<mesh port>`
 * (the node is found by its npub over the mesh) or `fips_addr=<ip:port>`
 * (older links: the node is dialed there, signer on mesh port 80). Twin of
 * Apple's `FipsSignerLink.swift`.
 *
 * The signer is reached through this app's FIPS engine
 * ([FipsBridge.signerIngress], no Nostr), and Go logs in with the loopback URL
 * of that mesh path as the link's only relay. No relay carries the signer.
 *
 * With no engine running (Mesh off), one is started for the signer alone,
 * Nostr off, throwaway node key; for a link with no address it also peers
 * with the fixed public seeds, which is how a node is found by npub without Nostr. [FipsMeshManager] stops it ([yieldEngine])
 * before starting its own.
 */
object FipsSignerLink {
    private const val TAG = "FipsSignerLink"

    /** The parts of a FIPS link. */
    data class Link(val signerPubkey: String, val node: String, val addrs: List<String>, val port: Int = 80)

    private val lock = Any()
    private var ownsEngine = false
    /** The signer-only engine was started with the public seeds. */
    private var ownsSeeds = false
    /** The mesh URL Go was last given, per signer pubkey. */
    private val given = HashMap<String, String>()

    /** The link Go logs in with, and whether its mesh path is new. */
    data class GoLink(val link: String, val pathChanged: Boolean)

    class Failure(message: String) : Exception(message)

    // ── Pure: parse and rewrite (unit tested) ────────────────────────────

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

    /**
     * [uri] with its relay set to [meshRelay] and the fips parts dropped.
     * Keys are compared decoded, so `%72elay=` cannot survive: Go decodes
     * it to `relay` and would dial it (Tron, #3819 item 2).
     */
    fun withMeshRelay(uri: String, meshRelay: String): String {
        val text = uri.trim()
        val head = text.substringBefore("?")
        val kept = query(text.substringAfter("?", "")).filter { it.first !in setOf("relay", "fips", "fips_addr", "fips_port", "mesh") }
        // mesh=1 tells Go this signer may be a locked phone waking up: a
        // longer first-connect wait (haven-go nip46_connect_wait.go).
        val all = listOf("relay" to meshRelay) + kept + listOf("mesh" to "1")
        return head + "?" + all.joinToString("&") { (k, v) -> URLEncoder.encode(k, "UTF-8") + "=" + URLEncoder.encode(v, "UTF-8") }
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

    // ── Engine ───────────────────────────────────────────────────────────

    /**
     * The link Go logs in with: unchanged for a relay link; for a FIPS link,
     * the mesh path. Throws [Failure] when the signer is out of reach.
     * Blocks up to ~10 s per address: off the main thread.
     */
    fun goLink(uri: String): GoLink {
        val link = parse(uri)
            ?: if (namesFips(uri)) throw Failure("This FIPS signer link is broken. Copy a new one from the signer app.")
            else return GoLink(uri, false)
        val byNpub = link.addrs.isEmpty()
        ensureEngine(seeds = byNpub)
        var res = FipsBridge.signerIngress(link.node, link.addrs, link.port)
        // The node may still be taking the link: a few tries. Found by npub, a
        // fresh engine first needs a place in the tree (NO_TREE): up to ~20 s.
        val deadline = System.currentTimeMillis() + if (byNpub) 20_000 else 0
        var attempt = 1
        while (res.url == null && (attempt < 4 || (res.error == FipsBridge.ERR_NO_TREE && System.currentTimeMillis() < deadline))) {
            Thread.sleep(500)
            res = FipsBridge.signerIngress(link.node, link.addrs, link.port)
            attempt++
        }
        val base = res.url ?: throw Failure(
            if (res.error == FipsBridge.ERR_NO_TREE) "Could not join the FIPS mesh to find the signer (${res.error}). Check this device's internet, then try again."
            else "Could not reach the signer over FIPS (${res.error}). Open the signer app on a device on the same network."
        )
        if (!base.startsWith("http://")) throw Failure("Bad mesh URL")
        val ws = "ws://" + base.removePrefix("http://")
        synchronized(lock) {
            val changed = given[link.signerPubkey] != ws
            given[link.signerPubkey] = ws
            return GoLink(withMeshRelay(uri, ws), changed)
        }
    }

    /** The signer-only engine's options: Nostr always off; the public seeds (fixed addresses) only when found by npub. */
    fun startOptions(seeds: Boolean) = FipsStartOptions(nostrOff = true, publicSeeds = seeds)

    /** The mesh service is about to start its own engine: stop the signer-only one. */
    fun yieldEngine() {
        val mine = synchronized(lock) {
            val m = ownsEngine
            ownsEngine = false
            if (m) { given.clear(); ownsSeeds = false }
            m
        }
        if (mine) FipsBridge.stop()
    }

    /**
     * The signer's session is gone (sign-out, or a dropped session): forget its
     * mesh path, and stop the signer-only engine once no signer uses it. An
     * engine [FipsMeshManager] started is never stopped here (Tron's audit N7).
     */
    fun release(signer: String) {
        val stop = synchronized(lock) {
            given.remove(signer)
            val s = ownsEngine && given.isEmpty()
            if (s) { ownsEngine = false; ownsSeeds = false }
            s
        }
        if (stop) FipsBridge.stop()
    }

    private fun ensureEngine(seeds: Boolean) {
        // The signer-only engine started for an addressed link has no seeds:
        // a link found by npub needs them, so start it again with them.
        val restart = synchronized(lock) {
            val r = ownsEngine && seeds && !ownsSeeds
            if (r) { ownsEngine = false; given.clear() }
            r
        }
        if (restart) FipsBridge.stop()
        if (FipsBridge.status().running) return
        val nsec = FipsBridge.generateNsec() ?: throw Failure("The FIPS mesh is not available in this build")
        val rc = FipsBridge.start(nsec, startOptions(seeds))
        if (rc != 0) throw Failure("The FIPS mesh did not start ($rc)")
        synchronized(lock) { ownsEngine = true; ownsSeeds = seeds }
        Log.i(TAG, "engine started for the signer alone (Nostr off)")
    }
}
