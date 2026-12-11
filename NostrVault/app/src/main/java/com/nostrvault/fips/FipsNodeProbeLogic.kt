package com.nostrvault.fips

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.longOrNull
import java.security.MessageDigest

/**
 * What the FIPS app (upstream `org.fips.node`, Origami74/fips-android) looks like from Nostr Vault on this phone.
 * Detection only (plan P5, RESEARCH/NV_NEXT_VERSION_WITH_FIPS_NODE §5): no traffic follows it yet. Twin of Apple's
 * `FipsNodeState` (`FipsNodeProbeLogic.swift`), plus the one Android-only step: the USE_NODE permission.
 */
sealed interface FipsNodeState {
    /** No FIPS app installed (or one that fails the checks in [FipsNodeProbeLogic.trustedService]). */
    data object Absent : FipsNodeState

    /** Installed, but the user hasn't let Nostr Vault use it (`org.fips.permission.USE_NODE`). */
    data object NeedsPermission : FipsNodeState

    /** Installed and allowed, but its node isn't up, or "Let other apps use this node" is off there. */
    data object InstalledIdle : FipsNodeState

    /** The node is up. [npub] is the node's key (never an account key), [address] its fd mesh address. */
    data class Running(val npub: String, val address: String, val peersConnected: Int) : FipsNodeState
}

/** The pure parts of [FipsNodeProbe], unit-tested in FipsNodeProbeLogicTest. */
object FipsNodeProbeLogic {
    const val PERMISSION = "org.fips.permission.USE_NODE"

    /** Upstream's applicationId (fips-android app/build.gradle.kts). Only this package is asked. */
    const val NODE_PACKAGE = "org.fips.node"

    /**
     * SHA-256 of the signing certificates the FIPS app may carry. Empty until upstream ships a signed release:
     * then [certAccepted] passes on the other checks alone. Add upstream's release cert here as soon as it exists.
     */
    val NODE_CERT_SHA256: List<String> = emptyList()

    /**
     * The FIPS service is believed only if it lives in [NODE_PACKAGE], is guarded by USE_NODE, that package is the
     * one that defines USE_NODE, and USE_NODE is a dangerous (user-granted) permission. A squatter that defines
     * USE_NODE first with protection normal, in its own package, fails every one of the last three; one that takes
     * the package name too still makes the user grant it, and is stopped outright once [NODE_CERT_SHA256] is set.
     * `addr == fd(npub)` in [state] is self-consistency, not trust. Android's twin of Apple's utun check (#3501).
     */
    fun trustedService(servicePackage: String?, servicePermission: String?, permissionOwner: String?, protectionBase: Int?): Boolean =
        servicePackage == NODE_PACKAGE && servicePermission == PERMISSION && permissionOwner == servicePackage &&
            protectionBase == PROTECTION_DANGEROUS

    /** True when no cert is pinned yet, or [signedWith] holds for one pinned cert (`pm.hasSigningCertificate`). */
    fun certAccepted(pins: List<String>, signedWith: (ByteArray) -> Boolean): Boolean =
        pins.isEmpty() || pins.any { pin -> hexBytes(pin)?.let(signedWith) == true }

    /** android.content.pm.PermissionInfo.PROTECTION_DANGEROUS, here so the JVM tests need no framework. */
    const val PROTECTION_DANGEROUS = 1

    private fun hexBytes(hex: String): ByteArray? {
        val h = hex.replace(":", "").lowercase()
        if (h.isEmpty() || h.length % 2 != 0) return null
        return runCatching { ByteArray(h.length / 2) { h.substring(it * 2, it * 2 + 2).toInt(16).toByte() } }.getOrNull()
    }

    /**
     * Reads the attach grant and a `status` reply. [npubHex] is the grant npub decoded to hex (the caller decodes).
     * Nil when the grant is not a FIPS identity: no npub, or an address that is not this npub's fd address.
     * Running needs a peer read that worked (`read_ms_ago` set, no `read_error`); upstream keeps its hub, and so
     * its identity and grants, while the node itself is off.
     */
    fun state(grantJson: String, npubHex: String?, statusJson: String?): FipsNodeState? {
        val grant = obj(grantJson) ?: return null
        val npub = grant.text("npub")?.takeIf { it.startsWith("npub1") } ?: return null
        val address = grant.text("addr") ?: return null
        if (npubHex == null || !sameAddress(address, fdAddress(npubHex) ?: return null)) return null
        val status = statusJson?.let(::obj) ?: return FipsNodeState.InstalledIdle
        if (status.text("ok") != "status") return FipsNodeState.InstalledIdle
        val read = (status["read_ms_ago"] as? JsonPrimitive)?.longOrNull != null
        val error = status["read_error"].let { it != null && it !is JsonNull }
        if (!read || error) return FipsNodeState.InstalledIdle
        val peers = status["peers"] as? JsonArray
        val connected = peers.orEmpty().count { ((it as? JsonObject)?.get("connected") as? JsonPrimitive)?.booleanOrNull == true }
        return FipsNodeState.Running(npub, address, connected)
    }

    private fun obj(text: String): JsonObject? = runCatching { Json.parseToJsonElement(text) as? JsonObject }.getOrNull()

    private fun JsonObject.text(key: String): String? = (this[key] as? JsonPrimitive)?.takeIf { it.isString }?.content

    /** A key's FIPS address: `fd` then the first 15 bytes of SHA-256(x-only key) (haven-go mesh_fd_listener.go). */
    fun fdAddress(pubkeyHex: String): String? {
        if (pubkeyHex.length != 64) return null
        val key = runCatching { ByteArray(32) { pubkeyHex.substring(it * 2, it * 2 + 2).toInt(16).toByte() } }.getOrNull() ?: return null
        val digest = MessageDigest.getInstance("SHA-256").digest(key)
        val bytes = byteArrayOf(0xfd.toByte()) + digest.copyOfRange(0, 15)
        return (0 until 8).joinToString(":") { i ->
            Integer.toHexString(((bytes[i * 2].toInt() and 0xff) shl 8) or (bytes[i * 2 + 1].toInt() and 0xff))
        }
    }

    /** Two IPv6 spellings of one address (zone dropped). */
    fun sameAddress(a: String, b: String): Boolean {
        val x = groups(a) ?: return false
        return x == groups(b)
    }

    private fun groups(text: String): List<Int>? {
        val bare = text.substringBefore('%').lowercase()
        if (bare.isEmpty() || bare.count { it == ':' } < 2) return null
        val halves = bare.split("::")
        if (halves.size > 2) return null
        fun parse(s: String): List<Int>? {
            if (s.isEmpty()) return emptyList()
            val parts = s.split(":")
            val out = parts.mapNotNull { g -> if (g.length in 1..4) g.toIntOrNull(16) else null }
            return if (out.size == parts.size) out else null
        }
        val head = parse(halves[0]) ?: return null
        val tail = (if (halves.size == 2) parse(halves[1]) else emptyList()) ?: return null
        val fill = 8 - head.size - tail.size
        if (halves.size == 1 && fill != 0 || fill < 0) return null
        return head + List(fill) { 0 } + tail
    }

    /** The one line in Mesh settings. Nil when the FIPS app is absent: no install nudge before release (Logen). */
    fun statusLine(state: FipsNodeState): String? = when (state) {
        FipsNodeState.Absent -> null
        FipsNodeState.NeedsPermission -> "FIPS is installed · Nostr Vault may not use it yet"
        FipsNodeState.InstalledIdle -> "FIPS is installed but not running"
        is FipsNodeState.Running -> "Using FIPS · " + shortNpub(state.npub) +
            if (state.peersConnected > 0) " · ${state.peersConnected} linked" else ""
    }

    fun shortNpub(npub: String): String = if (npub.length <= 18) npub else npub.take(10) + "…" + npub.takeLast(6)
}

/**
 * Moves only after two matching answers about 5 s apart, so the node starting, a restart or a network change doesn't
 * flip the state on one answer. Twin of Apple's `FipsNodeSwitchGate`.
 */
class FipsNodeSwitchGate {
    var current: FipsNodeState = FipsNodeState.Absent
        private set
    private var candidate: FipsNodeState? = null
    private var candidateAtMs = 0L

    /** Feeds one answer at [nowMs]. Returns true when [current] changed. */
    fun offer(state: FipsNodeState, nowMs: Long): Boolean {
        if (state == current) {
            candidate = null
            return false
        }
        val first = candidate
        if (first != null && state == first) {
            val gap = nowMs - candidateAtMs
            if (gap < MIN_GAP_MS) return false
            if (gap <= MAX_GAP_MS) {
                current = state
                candidate = null
                return true
            }
        }
        candidate = state
        candidateAtMs = nowMs
        return false
    }

    companion object {
        const val MIN_GAP_MS = 4_500L
        const val MAX_GAP_MS = 30_000L
    }
}
