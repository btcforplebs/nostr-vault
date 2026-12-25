package com.nostrvault.data.model

import com.nostrvault.relay.VerifiedEvents
import com.nostrvault.util.Bip340
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.longOrNull
import java.security.MessageDigest

/**
 * Who a live stream (NIP-53 kind 30311) shows as live. Its `p` tag marked Host
 * is written by whoever signs the event, so the person named there counts only
 * when one of these holds:
 *   (a) they signed the event themselves,
 *   (b) a streaming service in [SERVICES] signed it,
 *   (c) the tag carries their NIP-53 proof.
 * Otherwise the stream is its signer's. An event whose own signature is bad
 * shows nobody. The same rule, and the same test cases
 * (web-vault/test/live-host-cases.json, live-service-cases.json), as web `readers/live-host.js` and iOS.
 */
object LiveHost {
    /**
     * The keys streaming services sign their streamers' events with, each from
     * the service's own /.well-known/nostr.json (NIP-05) and seen on its streams.
     */
    val SERVICES: Map<String, String> = mapOf(
        "cf45a6ba1363ad7ed213a078e710d24115ae721c9b47bd1ebf4458eaefb4c2a5" to "zap.stream", // _@zap.stream
        "85df822a86599ffbe8143db1e1e1bf2d162fa60fc685c65515963e67cfd7499f" to "shosho.live", // shobot@shosho.live
        "849317bd734111b02d36091af6611ffb55b85a12364a9849bc14d41c6012f95d" to "streamroad.money", // _@streamroad.money
        "d3495bbc01ac822936ee78943d0db59768278cf834f63d6a356f85823f7121ff" to "letsfo.com", // s1@letsfo.com (Let's Fo Live)
    )

    /**
     * A kind 30311 event as a relay sent it, for a list of who is live, or
     * null when it isn't one or its own signature is bad.
     */
    fun stream(event: JsonObject, verify: (JsonObject) -> Boolean = { VerifiedEvents.verify(it) }): LiveStream? {
        if ((event["kind"] as? JsonPrimitive)?.intOrNull != LiveStream.KIND) return null
        val signer = (event["pubkey"] as? JsonPrimitive)?.takeIf { it.isString }?.content ?: return null
        val createdAt = (event["created_at"] as? JsonPrimitive)?.longOrNull ?: return null
        val tags = tagsOf(event) ?: return null
        if (!verify(event)) return null
        return ofVerified(signer, createdAt, tags)
    }

    /**
     * [stream] for an event whose signature is already checked:
     * [LiveStream.hostPubkey] is who counts as live, [LiveStream.namedHost]
     * whoever the event says hosts it.
     */
    fun ofVerified(signer: String, createdAt: Long, tags: List<List<String>>): LiveStream? =
        LiveStream.from(signer, createdAt, tags)?.copy(hostPubkey = host(signer, tags))

    /** Who counts as live on [signer]'s event with these [tags]; its signature must be checked first. */
    internal fun host(signer: String, tags: List<List<String>>): String {
        // lowercase(), not ignoreCase: that would also take look-alike letters, which web doesn't.
        val tag = tags.firstOrNull { it.size >= 4 && it[0] == "p" && it[3].lowercase() == "host" && it[1].isNotEmpty() }
            ?: return signer
        val named = tag[1]
        if (named == signer || !isHex(named, 64)) return signer
        return if (signer in SERVICES || isProven(signer, tags, tag)) named else signer
    }

    /** The event's tags, or null when one isn't a list of strings. */
    fun tagsOf(event: JsonObject): List<List<String>>? = (event["tags"] as? JsonArray)?.map { tag ->
        (tag as? JsonArray ?: return null).map { (it as? JsonPrimitive)?.takeIf { p -> p.isString }?.content ?: return null }
    }

    /**
     * A NIP-53 proof: the 5th term of the person's `p` tag, their signature
     * over the SHA-256 of the stream's address ("30311:<signer>:<d>", the d tag
     * exactly as it is written, not trimmed as [LiveStream.identifier] is).
     */
    private fun isProven(signer: String, tags: List<List<String>>, tag: List<String>): Boolean {
        val d = tags.firstOrNull { it.size >= 2 && it[0] == "d" }?.get(1) ?: return false
        val proof = tag.getOrNull(4)?.lowercase() ?: return false
        if (!isHex(proof, 128)) return false
        val key = "$proof:${tag[1]}:$signer:$d"
        synchronized(checked) { checked[key] }?.let { return it }
        val hash = MessageDigest.getInstance("SHA-256").digest("${LiveStream.KIND}:$signer:$d".toByteArray())
        val ok = Bip340.verify(bytes(proof), hash, bytes(tag[1]))
        synchronized(checked) { checked[key] = ok }
        return ok
    }

    /** Proofs already checked: a stream is announced again every minute or so, by every relay. */
    private val checked = object : LinkedHashMap<String, Boolean>(64, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Boolean>?) = size > 500
    }

    private fun isHex(s: String, length: Int) = s.length == length && s.all { it in '0'..'9' || it in 'a'..'f' }

    private fun bytes(hex: String) = ByteArray(hex.length / 2) { hex.substring(it * 2, it * 2 + 2).toInt(16).toByte() }
}
