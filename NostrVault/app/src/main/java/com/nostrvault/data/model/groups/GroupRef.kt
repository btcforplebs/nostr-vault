package com.nostrvault.data.model.groups

import com.nostrvault.fips.FipsUrl
import com.nostrvault.util.LocalHost
import java.io.ByteArrayOutputStream
import java.net.URI

/**
 * Where a NIP-29 group lives: its relay and its id on that relay. Two refs are
 * the same group only when both match (an id is local to its relay).
 *
 * Every way a group reaches the app goes through [parse] / [make]: a pasted
 * `naddr` of kind 39000, NIP-29's `host'groupid`, a relay and id typed apart,
 * and the `group` tags of a kind 10009. One parser, so one set of refusals: a
 * group relay must be `wss://` on a public host, never a `.fips` or mesh
 * address (a group must not make the app dial into the mesh or leak an npub
 * to DNS), and never this device's own loopback relays (the Vault).
 * Groups rebuild D1 (RESEARCH/NV_GROUPS_REBUILD_PLAN_2026_12_03.md); Apple
 * twin: Models/Groups/GroupRef.swift.
 */
data class GroupRef(
    /** Normalised: lowercase `wss://host[:port][/path]`, no trailing slash. */
    val relayUrl: String,
    val groupId: String,
) {
    /** NIP-29's `<host>'<group-id>`. */
    val canonicalId: String get() = "$host'$groupId"

    /**
     * The `relay'id` to share or type in: `host'id` for a relay at its host's
     * root, the full `wss://host/path'id` when the relay has a path, so two
     * groups that differ only by path never share one token.
     */
    val shareId: String get() =
        if (relayUrl.substringAfter("://").contains('/')) "$relayUrl'$groupId" else canonicalId

    /** The relay's host (with port, if any), for rows and errors. */
    val host: String get() = relayUrl.substringAfter("://").substringBefore('/')

    enum class ParseError {
        /** Not an naddr of kind 39000, a `host'id`, or a relay and id. */
        NOT_A_GROUP,
        /** The naddr names no relay to find the group on. */
        NO_RELAY,
        /** Not a usable relay address. */
        BAD_RELAY,
        /** `ws://` (unencrypted) on a host that isn't this device. */
        INSECURE_RELAY,
        /** A `.fips` or mesh address. */
        MESH_RELAY,
        /** This device (any loopback spelling, where the Vault relay listens) or the local network. */
        LOOPBACK_RELAY,
        /** The id has characters NIP-29 doesn't allow, or is too long. */
        BAD_ID,
    }

    /** A parse: the ref, or why there is none. */
    sealed class Parsed {
        data class Ok(val ref: GroupRef) : Parsed()
        data class Refused(val error: ParseError) : Parsed()

        fun refOrNull(): GroupRef? = (this as? Ok)?.ref
    }

    companion object {
        const val MAX_ID_LENGTH = 128

        /**
         * A relay and id as typed. [allowLoopbackWs] lets `ws://127.0.0.1`,
         * `ws://localhost` and `ws://[::1]` through; only a debug build run
         * against the local test relay passes it.
         */
        fun make(relay: String, groupId: String, allowLoopbackWs: Boolean = false): Parsed {
            val id = groupId.trim()
            if (!isValidId(id)) return Parsed.Refused(ParseError.BAD_ID)
            return when (val r = normalizeRelay(relay, allowLoopbackWs)) {
                is Relay.Ok -> Parsed.Ok(GroupRef(r.url, id))
                is Relay.Refused -> Parsed.Refused(r.error)
            }
        }

        /** A pasted reference: `naddr1…` (kind 39000; `nostr:` allowed), or `host'groupid` (`wss://` assumed). */
        fun parse(text: String, allowLoopbackWs: Boolean = false): Parsed {
            var value = text.trim()
            if (value.lowercase().startsWith("nostr:")) value = value.substring(6)
            if (value.lowercase().startsWith("naddr1")) return parseNaddr(value, allowLoopbackWs)
            val parts = value.split('\'')
            if (parts.size != 2 || parts[0].isEmpty() || parts[1].isEmpty()) return Parsed.Refused(ParseError.NOT_A_GROUP)
            val relay = if (parts[0].contains("://")) parts[0] else "wss://${parts[0]}"
            return make(relay, parts[1], allowLoopbackWs)
        }

        private fun parseNaddr(value: String, allowLoopbackWs: Boolean): Parsed {
            val payload = Bech32Tlv.decode(value.lowercase(), "naddr") ?: return Parsed.Refused(ParseError.NOT_A_GROUP)
            var dTag: String? = null
            val relays = mutableListOf<String>()
            var kind: Long? = null
            var i = 0
            while (i + 2 <= payload.size) {
                val type = payload[i].toInt() and 0xFF
                val length = payload[i + 1].toInt() and 0xFF
                i += 2
                if (i + length > payload.size) return Parsed.Refused(ParseError.NOT_A_GROUP)
                val bytes = payload.copyOfRange(i, i + length)
                i += length
                when (type) {
                    0 -> dTag = strictUtf8(bytes) ?: return Parsed.Refused(ParseError.NOT_A_GROUP)
                    1 -> strictUtf8(bytes)?.let { relays += it }
                    3 -> if (length == 4) kind = bytes.fold(0L) { acc, b -> (acc shl 8) or (b.toLong() and 0xFF) }
                }
            }
            val d = dTag
            if (kind != GroupKinds.METADATA.toLong() || d == null) return Parsed.Refused(ParseError.NOT_A_GROUP)
            val relay = relays.firstOrNull() ?: return Parsed.Refused(ParseError.NO_RELAY)
            return make(relay, d, allowLoopbackWs)
        }

        /** NIP-29 ids: `a-z0-9-_`; upper case is accepted, nothing that needs escaping. */
        fun isValidId(id: String): Boolean =
            id.isNotEmpty() && id.length <= MAX_ID_LENGTH &&
                id.all { it in 'a'..'z' || it in 'A'..'Z' || it in '0'..'9' || it == '-' || it == '_' }

        internal sealed class Relay {
            data class Ok(val url: String) : Relay()
            data class Refused(val error: ParseError) : Relay()
        }

        internal fun normalizeRelay(raw: String, allowLoopbackWs: Boolean): Relay {
            val uri = try { URI(raw.trim()) } catch (_: Exception) { return Relay.Refused(ParseError.BAD_RELAY) }
            if (uri.isOpaque) return Relay.Refused(ParseError.BAD_RELAY)
            val scheme = uri.scheme?.lowercase() ?: return Relay.Refused(ParseError.BAD_RELAY)
            val authority = uri.rawAuthority ?: return Relay.Refused(ParseError.BAD_RELAY)
            if (authority.contains('@') || uri.rawQuery != null || uri.rawFragment != null) {
                return Relay.Refused(ParseError.BAD_RELAY)
            }
            // java.net.URI leaves host null for names it can't read (a trailing
            // dot, an underscore): read the host from the authority then.
            val host = (uri.host ?: authority.let { a ->
                if (a.startsWith("[")) a.substringBefore(']') + "]" else a.substringBefore(':')
            }).lowercase().trim('[', ']')
            if (host.isEmpty()) return Relay.Refused(ParseError.BAD_RELAY)
            if (FipsUrl.isFipsHost(host)) return Relay.Refused(ParseError.MESH_RELAY)
            // This device's own relays (the Vault) listen on loopback: a group
            // must never point the app at them, over ws or wss.
            // Nor at the local network (a LAN box, the router): only the local
            // test relay may use loopback, and only with the debug flag.
            if (LocalHost.isLocal(host) && !(allowLoopbackWs && LocalHost.isLoopback(host))) {
                return Relay.Refused(ParseError.LOOPBACK_RELAY)
            }
            when (scheme) {
                "wss" -> Unit
                "ws" -> if (!allowLoopbackWs || !LocalHost.isLoopback(host)) return Relay.Refused(ParseError.INSECURE_RELAY)
                "fipsmesh", "nvfips" -> return Relay.Refused(ParseError.MESH_RELAY)
                else -> return Relay.Refused(ParseError.BAD_RELAY)
            }
            val port = if (uri.port != -1) ":${uri.port}" else authority.substringAfterLast(']', authority)
                .let { tail -> if (tail.contains(':')) ":" + tail.substringAfterLast(':') else "" }
            if (port.length > 1 && port.drop(1).toIntOrNull() == null) return Relay.Refused(ParseError.BAD_RELAY)
            val path = (uri.rawPath ?: "").trimEnd('/')
            val hostPart = if (host.contains(':')) "[$host]" else host
            return Relay.Ok("$scheme://$hostPart$port$path")
        }

        private fun strictUtf8(bytes: ByteArray): String? = try {
            Charsets.UTF_8.newDecoder()
                .onMalformedInput(java.nio.charset.CodingErrorAction.REPORT)
                .onUnmappableCharacter(java.nio.charset.CodingErrorAction.REPORT)
                .decode(java.nio.ByteBuffer.wrap(bytes)).toString()
        } catch (_: java.nio.charset.CharacterCodingException) {
            null
        }
    }
}

/** The NIP-29 kinds the app reads and writes. */
object GroupKinds {
    const val CHAT = 9
    const val PUT_USER = 9000
    const val REMOVE_USER = 9001
    const val JOIN_REQUEST = 9021
    const val LEAVE_REQUEST = 9022
    const val SIMPLE_GROUPS_LIST = 10009
    const val METADATA = 39000
    const val ADMINS = 39001
    const val MEMBERS = 39002
}

/**
 * BIP-173 bech32 with the checksum checked, pure Kotlin so JVM tests run it
 * (HavenBridge's decoder loads the native library). [encode] is for tests.
 */
internal object Bech32Tlv {
    private const val CHARSET = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"

    fun decode(s: String, hrp: String): ByteArray? {
        val pos = s.lastIndexOf('1')
        if (pos < 1 || s.substring(0, pos) != hrp || s.length - pos - 1 < 6) return null
        val words = s.substring(pos + 1).map { CHARSET.indexOf(it) }
        if (words.any { it < 0 }) return null
        if (polymod(expand(hrp) + words) != 1) return null
        var acc = 0
        var bits = 0
        val out = ByteArrayOutputStream()
        for (w in words.dropLast(6)) {
            acc = (acc shl 5) or w
            bits += 5
            if (bits >= 8) {
                bits -= 8
                out.write((acc shr bits) and 0xff)
            }
        }
        if (bits >= 5 || ((acc shl (8 - bits)) and 0xff) != 0) return null
        return out.toByteArray()
    }

    fun encode(hrp: String, data: ByteArray): String {
        val words = mutableListOf<Int>()
        var acc = 0
        var bits = 0
        for (b in data) {
            acc = (acc shl 8) or (b.toInt() and 0xff)
            bits += 8
            while (bits >= 5) {
                bits -= 5
                words += (acc shr bits) and 31
            }
        }
        if (bits > 0) words += (acc shl (5 - bits)) and 31
        val mod = polymod(expand(hrp) + words + List(6) { 0 }) xor 1
        val checksum = List(6) { (mod shr (5 * (5 - it))) and 31 }
        return hrp + "1" + (words + checksum).joinToString("") { CHARSET[it].toString() }
    }

    private fun expand(hrp: String): List<Int> = hrp.map { it.code shr 5 } + 0 + hrp.map { it.code and 31 }

    private fun polymod(values: List<Int>): Int {
        val gen = intArrayOf(0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3)
        var chk = 1
        for (v in values) {
            val top = chk ushr 25
            chk = ((chk and 0x1ffffff) shl 5) xor v
            for (i in 0 until 5) if ((top shr i) and 1 == 1) chk = chk xor gen[i]
        }
        return chk
    }
}
