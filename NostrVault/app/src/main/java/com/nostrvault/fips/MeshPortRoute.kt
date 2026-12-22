package com.nostrvault.fips

import android.util.Log
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.Inet6Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.UnknownHostException
import okhttp3.Dns
import okhttp3.OkHttpClient
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.concurrent.ConcurrentHashMap

/**
 * How the in-app browser reaches a `.fips` site on a port other than 80: through FIPS Node's tunnel, to the
 * site's own fd address (iOS/Mac: MeshPortRoute.swift + FipsURL.hasMeshRoute).
 *
 * The mesh door in the app serves port 80 only. Another port needs FIPS Node (the separate VPN app), whose
 * tunnel routes fd00::/8. The address is the one the npub derives (`fd` + the first 15 bytes of
 * SHA-256(pubkey)), so it is never taken from a resolver. The request keeps the site's name (in `Host` too) and its
 * socket goes to that literal address ([client]); an fd literal can only take the tunnel's fd00::/8 route.
 *
 * Unlike iOS, FIPS Node on Android sets no DNS server for its tunnel, so `<npub>.fips` is never handed to the
 * system resolver (it would go to the network's DNS). Before the first dial the npub is asked once of FIPS Node's
 * own loopback DNS (`[::1]:5354`, when the node has `dns.enabled` with `bind_addr: "::1"`), which tells the node
 * the key behind the address. Without that responder the dial still goes out; it reaches the site when the node
 * already knows the key.
 */
object MeshPortRoute {
    /** FIPS's own `.fips` DNS responder (fips `dns.bind_addr` `::1`, `dns.port` 5354). Loopback only. */
    const val NODE_DNS_PORT = 5354
    /** One ask of that responder; nothing listening answers at once (port unreachable) or not at all. */
    const val LOOKUP_TIMEOUT_MS = 2_000

    private const val TAG = "MeshPortRoute"
    private val TAILSCALE = byteArrayOf(0xfd.toByte(), 0x7a, 0x11, 0x5c, 0xa1.toByte(), 0xe0.toByte())

    /** A FIPS address: fd00::/8, not Tailscale's fd7a:115c:a1e0::/48, not scoped. */
    fun isFipsAddress(address: InetAddress): Boolean {
        if (address !is Inet6Address) return false
        val b = address.address
        if (b[0] != 0xfd.toByte()) return false
        return !(0 until 6).all { b[it] == TAILSCALE[it] }
    }

    /**
     * Whether a tunnel (`tun…`, an Android VPN) holds a FIPS address. Read from the OS, never from the node. A
     * router's fd… LAN prefix on Wi-Fi (`wlan0`) is not one. Without a route, another port has no way to the site.
     */
    fun hasMeshRoute(interfaces: List<Pair<String, InetAddress>>): Boolean =
        interfaces.any { (name, address) -> name.startsWith("tun") && isFipsAddress(address) }

    /** This device's interface addresses, with their interface names. Empty when the OS won't say. */
    fun interfaceAddresses(): List<Pair<String, InetAddress>> = try {
        NetworkInterface.getNetworkInterfaces()?.toList().orEmpty()
            .filter { runCatching { it.isUp }.getOrDefault(false) }
            .flatMap { nif -> nif.inetAddresses.toList().map { nif.name to it } }
    } catch (_: Exception) {
        emptyList()
    }

    /** The fd address [npub] derives (fips `FipsAddress::from_node_addr`), or null for anything not an npub. */
    fun fipsAddress(npub: String): Inet6Address? {
        val key = npubKey(npub) ?: return null
        val digest = MessageDigest.getInstance("SHA-256").digest(key)
        val bytes = ByteArray(16)
        bytes[0] = 0xfd.toByte()
        System.arraycopy(digest, 0, bytes, 1, 15)
        return InetAddress.getByAddress(bytes) as Inet6Address
    }

    /**
     * [base] with its names answered here: `<npub>.fips` is [address], any other name fails. The request keeps
     * the site's own URL (`http://<npub>.fips:<port>/…`, so `Host` is the site's name and port, and the app's
     * cleartext rule for `.fips` applies), and its socket goes to the fd literal. The system resolver is never
     * asked.
     */
    fun client(base: OkHttpClient, npub: String, address: InetAddress): OkHttpClient {
        val name = "$npub.fips"
        return base.newBuilder()
            .dns(object : Dns {
                override fun lookup(hostname: String): List<InetAddress> =
                    if (hostname.equals(name, ignoreCase = true)) listOf(address) else throw UnknownHostException(hostname)
            })
            .build()
    }

    /** The npub's 32-byte key, checksum checked: a mistyped npub must not become a stranger's address. */
    internal fun npubKey(npub: String): ByteArray? {
        val text = npub.lowercase()
        val sep = text.lastIndexOf('1')
        if (sep < 1 || text.substring(0, sep) != "npub" || text.length - sep - 1 < 6) return null
        val values = text.substring(sep + 1).map { c -> CHARSET.indexOf(c).takeIf { it >= 0 } ?: return null }
        if (polymod(hrpExpand("npub") + values) != 1) return null
        var acc = 0
        var bits = 0
        val out = ArrayList<Byte>()
        for (v in values.dropLast(6)) {
            acc = (acc shl 5) or v
            bits += 5
            if (bits >= 8) {
                bits -= 8
                out += ((acc shr bits) and 0xff).toByte()
            }
        }
        if (bits >= 5 || ((acc shl (8 - bits)) and 0xff) != 0) return null
        return out.toByteArray().takeIf { it.size == 32 }
    }

    private const val CHARSET = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"

    private fun hrpExpand(hrp: String) = hrp.map { it.code shr 5 } + 0 + hrp.map { it.code and 31 }

    private fun polymod(values: List<Int>): Int {
        val gen = intArrayOf(0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3)
        var chk = 1
        for (v in values) {
            val top = chk shr 25
            chk = ((chk and 0x1ffffff) shl 5) xor v
            for (i in 0 until 5) if ((top shr i) and 1 == 1) chk = chk xor gen[i]
        }
        return chk
    }

    // FIPS Node's loopback DNS

    /** A one-question AAAA query for [name], recursion not asked. */
    internal fun dnsQuery(name: String, id: Int): ByteArray {
        val out = java.io.ByteArrayOutputStream()
        out.write(id shr 8 and 0xff); out.write(id and 0xff)
        out.write(0); out.write(0) // flags
        out.write(0); out.write(1) // QDCOUNT
        repeat(6) { out.write(0) }
        for (label in name.trimEnd('.').split('.')) {
            val b = label.toByteArray(Charsets.US_ASCII)
            require(b.size in 1..63) { "bad label" }
            out.write(b.size); out.write(b)
        }
        out.write(0)
        out.write(0); out.write(28) // AAAA
        out.write(0); out.write(1) // IN
        return out.toByteArray()
    }

    /** The AAAA answers of a reply to query [id]; empty for another id, an error code, or a short packet. */
    internal fun dnsAnswers(reply: ByteArray, length: Int, id: Int): List<InetAddress> {
        fun u16(i: Int) = ((reply[i].toInt() and 0xff) shl 8) or (reply[i + 1].toInt() and 0xff)
        try {
            if (length < 12 || u16(0) != id || (reply[2].toInt() and 0x80) == 0 || (reply[3].toInt() and 0x0f) != 0) return emptyList()
            val qd = u16(4)
            val an = u16(6)
            var i = 12
            fun skipName() {
                while (true) {
                    val l = reply[i].toInt() and 0xff
                    if (l and 0xc0 == 0xc0) { i += 2; return }
                    i += 1
                    if (l == 0) return
                    i += l
                }
            }
            repeat(qd) { skipName(); i += 4 }
            val out = ArrayList<InetAddress>()
            repeat(an) {
                skipName()
                val type = u16(i)
                val rdLength = u16(i + 8)
                i += 10
                if (i + rdLength > length) return out
                if (type == 28 && rdLength == 16) out += InetAddress.getByAddress(reply.copyOfRange(i, i + 16))
                i += rdLength
            }
            return out
        } catch (_: IndexOutOfBoundsException) {
            return emptyList()
        }
    }

    /**
     * Asks FIPS Node's loopback DNS for `<npub>.fips` once, so the node learns the key behind the address. True
     * when it answered the npub's own address. Blocks up to [LOOKUP_TIMEOUT_MS].
     */
    fun prime(npub: String, own: InetAddress, dnsPort: Int = NODE_DNS_PORT): Boolean {
        val id = SecureRandom().nextInt(0x10000)
        return try {
            DatagramSocket().use { socket ->
                socket.soTimeout = LOOKUP_TIMEOUT_MS
                val server = InetSocketAddress(InetAddress.getByAddress(ByteArray(15) + byteArrayOf(1)), dnsPort)
                val query = dnsQuery("$npub.fips", id)
                socket.send(DatagramPacket(query, query.size, server))
                val buf = ByteArray(1500)
                val packet = DatagramPacket(buf, buf.size)
                socket.receive(packet)
                if (packet.address != server.address) return false
                dnsAnswers(buf, packet.length, id).any { it == own }
            }
        } catch (_: Exception) {
            false
        }
    }

    /** The live route: the OS's interfaces, and each npub's address primed once. */
    object Live : MeshSiteFetcher.PortRoute {
        private val primed = ConcurrentHashMap<String, InetAddress>()

        override fun hasMeshRoute(): Boolean = hasMeshRoute(interfaceAddresses())

        override fun address(npub: String): InetAddress? {
            primed[npub]?.let { return it }
            val own = fipsAddress(npub) ?: return null
            if (prime(npub, own)) {
                primed[npub] = own
            } else {
                // Not cached: the next request asks the node again.
                Log.i(TAG, "${npub.take(12)}….fips: FIPS Node's DNS ([::1]:$NODE_DNS_PORT) didn't answer; dialing the fd address anyway")
            }
            return own
        }

        override fun forget(npub: String) {
            primed.remove(npub)
        }
    }
}
