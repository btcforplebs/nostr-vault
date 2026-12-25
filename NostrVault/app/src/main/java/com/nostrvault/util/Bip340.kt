package com.nostrvault.util

import java.math.BigInteger
import java.security.MessageDigest

/**
 * BIP-340 (Schnorr over secp256k1): the check only, of a signature over a hash
 * that isn't an event id. The relay's native library checks events
 * ([com.nostrvault.relay.VerifiedEvents]) but takes nothing else. Reads public
 * data alone, so it doesn't need constant time; never sign with this.
 */
object Bip340 {
    private val P = BigInteger("FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFC2F", 16)
    private val N = BigInteger("FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141", 16)
    private val SEVEN = BigInteger.valueOf(7)
    private val G = Point(
        BigInteger("79BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798", 16),
        BigInteger("483ADA7726A3C4655DA4FBFC0E1108A8FD17B448A68554199C47D08FFB10D4B8", 16),
        BigInteger.ONE,
    )

    /** Jacobian coordinates; z = 0 is the point at infinity. */
    private class Point(val x: BigInteger, val y: BigInteger, val z: BigInteger) {
        val isInfinity get() = z.signum() == 0
    }

    private val INFINITY = Point(BigInteger.ONE, BigInteger.ONE, BigInteger.ZERO)

    /** Whether [signature] (64 bytes) is [pubkey]'s (32 bytes, x only) over [message]. */
    fun verify(signature: ByteArray, message: ByteArray, pubkey: ByteArray): Boolean {
        if (signature.size != 64 || pubkey.size != 32) return false
        val key = liftX(BigInteger(1, pubkey)) ?: return false
        val rBytes = signature.copyOfRange(0, 32)
        val r = BigInteger(1, rBytes)
        val s = BigInteger(1, signature.copyOfRange(32, 64))
        if (r >= P || s >= N) return false
        val e = BigInteger(1, taggedHash("BIP0340/challenge", rBytes, pubkey, message)).mod(N)

        // R = s*G - e*P, both products in one pass.
        val minusE = N.subtract(e).mod(N)
        val both = add(G, key)
        var point = INFINITY
        for (bit in maxOf(s.bitLength(), minusE.bitLength()) - 1 downTo 0) {
            point = double(point)
            val g = s.testBit(bit)
            val k = minusE.testBit(bit)
            if (g && k) point = add(point, both) else if (g) point = add(point, G) else if (k) point = add(point, key)
        }
        if (point.isInfinity) return false
        val zInverse = point.z.modInverse(P)
        val zInverse2 = zInverse.multiply(zInverse).mod(P)
        val y = point.y.multiply(zInverse2).multiply(zInverse).mod(P)
        return !y.testBit(0) && point.x.multiply(zInverse2).mod(P) == r
    }

    /** The point with this x and an even y, or null when x is not on the curve. */
    private fun liftX(x: BigInteger): Point? {
        if (x >= P) return null
        val square = x.multiply(x).multiply(x).add(SEVEN).mod(P)
        val y = square.modPow(P.add(BigInteger.ONE).shiftRight(2), P)
        if (y.multiply(y).mod(P) != square) return null
        return Point(x, if (y.testBit(0)) P.subtract(y) else y, BigInteger.ONE)
    }

    private fun double(a: Point): Point {
        if (a.isInfinity) return a
        val y2 = a.y.multiply(a.y).mod(P)
        val s = a.x.multiply(y2).shiftLeft(2).mod(P)
        val m = a.x.multiply(a.x).multiply(BigInteger.valueOf(3)).mod(P)
        val x = m.multiply(m).subtract(s.shiftLeft(1)).mod(P)
        val y = m.multiply(s.subtract(x)).subtract(y2.multiply(y2).shiftLeft(3)).mod(P)
        return Point(x, y, a.y.multiply(a.z).shiftLeft(1).mod(P))
    }

    private fun add(a: Point, b: Point): Point {
        if (a.isInfinity) return b
        if (b.isInfinity) return a
        val az2 = a.z.multiply(a.z).mod(P)
        val bz2 = b.z.multiply(b.z).mod(P)
        val u1 = a.x.multiply(bz2).mod(P)
        val u2 = b.x.multiply(az2).mod(P)
        val s1 = a.y.multiply(bz2).mod(P).multiply(b.z).mod(P)
        val s2 = b.y.multiply(az2).mod(P).multiply(a.z).mod(P)
        if (u1 == u2) return if (s1 == s2) double(a) else INFINITY
        val h = u2.subtract(u1)
        val r = s2.subtract(s1)
        val h2 = h.multiply(h).mod(P)
        val h3 = h2.multiply(h).mod(P)
        val v = u1.multiply(h2).mod(P)
        val x = r.multiply(r).subtract(h3).subtract(v.shiftLeft(1)).mod(P)
        val y = r.multiply(v.subtract(x)).subtract(s1.multiply(h3)).mod(P)
        return Point(x, y, a.z.multiply(b.z).mod(P).multiply(h).mod(P))
    }

    internal fun taggedHash(tag: String, vararg parts: ByteArray): ByteArray {
        val digest = MessageDigest.getInstance("SHA-256")
        val tagHash = digest.digest(tag.toByteArray())
        digest.update(tagHash)
        digest.update(tagHash)
        parts.forEach(digest::update)
        return digest.digest()
    }
}
