package com.nostrvault.fips

import android.util.Log
import java.net.URLDecoder
import java.net.URLEncoder

/**
 * Sign-in to a FIPS-only NIP-46 signer (Clave FIPS): a bunker link with
 * `fips=<node npub>` and `fips_addr=<ip:port>` instead of a relay. Twin of
 * Apple's `FipsSignerLink.swift`.
 *
 * The signer's node is dialed at its addresses through this app's FIPS engine
 * ([FipsBridge.signerIngress], no Nostr), and Go logs in with the loopback URL
 * of that mesh path as the link's only relay. No relay carries the signer.
 *
 * With no engine running (Mesh off), one is started for the signer alone,
 * Nostr off, throwaway node key. [FipsMeshManager] stops it ([yieldEngine])
 * before starting its own.
 */
object FipsSignerLink {
    private const val TAG = "FipsSignerLink"

    /** The parts of a FIPS link. */
    data class Link(val signerPubkey: String, val node: String, val addrs: List<String>)

    private val lock = Any()
    private var ownsEngine = false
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
        val node = params.firstOrNull { it.first == "fips" }?.second?.trim().orEmpty()
        if (node.isEmpty() || !isNpub(node)) return null
        val addrs = params.filter { it.first == "fips_addr" }.map { it.second.trim() }.filter(::isHostPort)
        // No address = the node could only be found through Nostr: refused,
        // the signer path never touches a relay (Tron, #3816 item 1).
        if (addrs.isEmpty()) return null
        return Link(pubkey, node, addrs)
    }

    /**
     * [uri] with its relay set to [meshRelay] and the fips parts dropped.
     * Keys are compared decoded, so `%72elay=` cannot survive: Go decodes
     * it to `relay` and would dial it (Tron, #3819 item 2).
     */
    fun withMeshRelay(uri: String, meshRelay: String): String {
        val text = uri.trim()
        val head = text.substringBefore("?")
        val kept = query(text.substringAfter("?", "")).filter { it.first !in setOf("relay", "fips", "fips_addr") }
        val all = listOf("relay" to meshRelay) + kept
        return head + "?" + all.joinToString("&") { (k, v) -> URLEncoder.encode(k, "UTF-8") + "=" + URLEncoder.encode(v, "UTF-8") }
    }

    fun isHostPort(s: String): Boolean {
        val colon = s.lastIndexOf(':')
        if (colon <= 0) return false
        val port = s.substring(colon + 1).toIntOrNull() ?: return false
        if (port !in 1..65535) return false
        var host = s.substring(0, colon)
        if (host.startsWith("[") && host.endsWith("]")) host = host.substring(1, host.length - 1)
        return host.isNotEmpty() && host.all { it.isLetterOrDigit() && it.code < 128 || it == '.' || it == '-' || it == ':' }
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
        val link = parse(uri) ?: return GoLink(uri, false)
        ensureEngine()
        var res = FipsBridge.signerIngress(link.node, link.addrs)
        // The node may still be taking the link: a few tries.
        repeat(3) {
            if (res.url != null) return@repeat
            Thread.sleep(500)
            res = FipsBridge.signerIngress(link.node, link.addrs)
        }
        val base = res.url ?: throw Failure("Could not reach the signer over FIPS (${res.error}). Open the signer app on a device on the same network.")
        if (!base.startsWith("http://")) throw Failure("Bad mesh URL")
        val ws = "ws://" + base.removePrefix("http://")
        synchronized(lock) {
            val changed = given[link.signerPubkey] != ws
            given[link.signerPubkey] = ws
            return GoLink(withMeshRelay(uri, ws), changed)
        }
    }

    /** The mesh service is about to start its own engine: stop the signer-only one. */
    fun yieldEngine() {
        val mine = synchronized(lock) {
            val m = ownsEngine
            ownsEngine = false
            if (m) given.clear()
            m
        }
        if (mine) FipsBridge.stop()
    }

    private fun ensureEngine() {
        if (FipsBridge.status().running) return
        val nsec = FipsBridge.generateNsec() ?: throw Failure("The FIPS mesh is not available in this build")
        val rc = FipsBridge.start(nsec, FipsStartOptions(nostrOff = true))
        if (rc != 0) throw Failure("The FIPS mesh did not start ($rc)")
        synchronized(lock) { ownsEngine = true }
        Log.i(TAG, "engine started for the signer alone (Nostr off)")
    }
}
