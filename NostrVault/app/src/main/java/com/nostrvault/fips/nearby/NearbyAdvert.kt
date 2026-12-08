package com.nostrvault.fips.nearby

/**
 * What a nearby phone says about itself, and who opens the link. Pure: no radio here. The twin of Apple's
 * NearbyAdvert (Services/Nearby/NearbyAdvert.swift, #3315), so an Android and an iPhone agree.
 *
 * The advert is the standard FIPS one: DNS-SD `_fips._udp`, TXT `npub` (the MESH key, never the account key) and
 * `v`. No device name and no IP. The service name is random per run.
 */
object NearbyAdvert {
    const val SERVICE_TYPE = "_fips._udp"
    const val VERSION = "1"

    /** At most this many nearby links at once. */
    const val MAX_PEERS = 8

    /** The engine does not redial a nearby peer itself, so the dialing side hands it the address again this often. */
    const val REDIAL_LINKED_MS = 60_000L

    /** An unlinked peer is tried again this often. */
    const val REDIAL_UNLINKED_MS = 10_000L

    /**
     * The larger npub waits for the smaller one to dial (Apple's rule). If no link comes up in this long, it dials
     * anyway: the other side may not see our advert (multicast filtered on a hotspot, or an AWDL-only build).
     */
    const val FALLBACK_DIAL_MS = 30_000L

    /** The only TXT keys sent. */
    fun txt(meshNpub: String): Map<String, String> = mapOf("npub" to meshNpub, "v" to VERSION)

    /** The peer's mesh npub from its TXT, or null for a record we cannot use (none, malformed, or our own). */
    fun peerNpub(txt: Map<String, String>, ownNpub: String): String? {
        val npub = txt["npub"]?.trim() ?: return null
        return npub.takeIf { isNpub(it) && it != ownNpub }
    }

    /** Shape check only (bech32 `npub1` + 58 chars); the engine checks the key. */
    fun isNpub(s: String): Boolean =
        s.length == 63 && s.startsWith("npub1") && s.drop(5).all { it in BECH32 }

    /** Only the side with the smaller npub opens the link, so two phones never build two at once. */
    fun shouldDial(own: String, peer: String): Boolean = own < peer

    /** A random service name per run: `nv-` and 8 hex digits. */
    fun randomServiceName(random: kotlin.random.Random = kotlin.random.Random.Default): String =
        "nv-" + "%08x".format(random.nextInt().toLong() and 0xffffffffL)

    private const val BECH32 = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"
}
