package com.nostrvault.service.dmrelays

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonPrimitive
import java.math.BigInteger
import java.security.MessageDigest
import java.security.SecureRandom

/** A throwaway key that signs real Nostr events (BIP-340), for tests on the JVM, where the engine isn't loaded. */
internal class TestNostrKey {
    private val secret = BigInteger(256, SecureRandom()).mod(N - BigInteger.ONE) + BigInteger.ONE
    private val point = mul(G, secret)!!
    val pubkey: String = hex(bytes(point.first))

    fun event(kind: Int, createdAt: Long, tags: List<List<String>>, content: String = ""): JsonObject {
        val tagJson = JsonArray(tags.map { t -> JsonArray(t.map(::JsonPrimitive)) })
        val id = eventId(pubkey, createdAt, kind, tagJson, content)
        return JsonObject(
            mapOf(
                "id" to JsonPrimitive(hex(id)), "pubkey" to JsonPrimitive(pubkey), "created_at" to JsonPrimitive(createdAt),
                "kind" to JsonPrimitive(kind), "tags" to tagJson, "content" to JsonPrimitive(content), "sig" to JsonPrimitive(hex(sign(id))),
            ),
        )
    }

    private fun sign(msg: ByteArray): ByteArray {
        val d = if (point.second.testBit(0)) N - secret else secret
        val k0 = BigInteger(256, SecureRandom()).mod(N - BigInteger.ONE) + BigInteger.ONE
        val r = mul(G, k0)!!
        val k = if (r.second.testBit(0)) N - k0 else k0
        return bytes(r.first) + bytes((k + challenge(bytes(r.first), bytes(point.first), msg) * d).mod(N))
    }

    companion object {
        private val P = BigInteger("FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFC2F", 16)
        private val N = BigInteger("FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141", 16)
        private val G = BigInteger("79BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798", 16) to
            BigInteger("483ADA7726A3C4655DA4FBFC0E1108A8FD17B448A68554199C47D08FFB10D4B8", 16)
        private val TWO = BigInteger.valueOf(2)
        private val THREE = BigInteger.valueOf(3)

        /** Whether [eventJson]'s id and signature are right: stands in for the engine's check. */
        fun verify(eventJson: String): Boolean = runCatching {
            val e = Json.parseToJsonElement(eventJson) as JsonObject
            fun text(name: String) = e.getValue(name).jsonPrimitive.content
            val id = eventId(text("pubkey"), text("created_at").toLong(), text("kind").toInt(), e.getValue("tags").jsonArray, text("content"))
            if (hex(id) != text("id")) return false
            val sig = unhex(text("sig"))
            val x = BigInteger(text("pubkey"), 16)
            val square = (x.modPow(THREE, P) + BigInteger.valueOf(7)).mod(P)
            val root = square.modPow((P + BigInteger.ONE) / BigInteger.valueOf(4), P)
            if (root.modPow(TWO, P) != square) return false
            val key = x to if (root.testBit(0)) P - root else root
            val r = sig.copyOfRange(0, 32)
            val s = BigInteger(1, sig.copyOfRange(32, 64))
            val c = challenge(r, bytes(x), id)
            val got = add(mul(G, s), mul(key, (N - c).mod(N))) ?: return false
            !got.second.testBit(0) && got.first == BigInteger(1, r)
        }.getOrDefault(false)

        private fun eventId(pubkey: String, at: Long, kind: Int, tags: JsonArray, content: String): ByteArray = sha256(
            JsonArray(listOf(JsonPrimitive(0), JsonPrimitive(pubkey), JsonPrimitive(at), JsonPrimitive(kind), tags, JsonPrimitive(content)))
                .toString().toByteArray(),
        )

        private fun challenge(r: ByteArray, key: ByteArray, msg: ByteArray): BigInteger {
            val tag = sha256("BIP0340/challenge".toByteArray())
            return BigInteger(1, sha256(tag + tag + r + key + msg)).mod(N)
        }

        private fun add(a: Pair<BigInteger, BigInteger>?, b: Pair<BigInteger, BigInteger>?): Pair<BigInteger, BigInteger>? {
            if (a == null) return b
            if (b == null) return a
            if (a.first == b.first && a.second != b.second) return null
            val slope = if (a == b) (THREE * a.first * a.first * (TWO * a.second).modInverse(P)).mod(P)
            else ((b.second - a.second) * (b.first - a.first).mod(P).modInverse(P)).mod(P)
            val x = (slope * slope - a.first - b.first).mod(P)
            return x to (slope * (a.first - x) - a.second).mod(P)
        }

        private fun mul(point: Pair<BigInteger, BigInteger>, times: BigInteger): Pair<BigInteger, BigInteger>? {
            var out: Pair<BigInteger, BigInteger>? = null
            var step: Pair<BigInteger, BigInteger>? = point
            for (i in 0 until times.bitLength()) {
                if (times.testBit(i)) out = add(out, step)
                step = add(step, step)
            }
            return out
        }

        private fun sha256(b: ByteArray) = MessageDigest.getInstance("SHA-256").digest(b)
        private fun bytes(n: BigInteger): ByteArray = unhex(n.toString(16).padStart(64, '0'))
        private fun hex(b: ByteArray) = b.joinToString("") { "%02x".format(it) }
        private fun unhex(s: String) = ByteArray(s.length / 2) { s.substring(it * 2, it * 2 + 2).toInt(16).toByte() }
    }
}
