package com.nostrvault.util

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class Bip340Test {
    private fun bytes(hex: String) = hex.chunked(2).map { it.toInt(16).toByte() }.toByteArray()

    /** The BIP's own vectors: https://github.com/bitcoin/bips/blob/master/bip-0340/test-vectors.csv */
    @Test fun `the test vectors of BIP-340`() {
        val rows = javaClass.getResource("/bip340-test-vectors.csv")!!.readText().lines().drop(1).filter { it.isNotBlank() }
        assertEquals(19, rows.size)
        for (row in rows) {
            val c = row.split(",")
            assertEquals("vector ${c[0]} ${c.getOrNull(7)}", c[6] == "TRUE", Bip340.verify(bytes(c[5]), bytes(c[4]), bytes(c[2])))
        }
    }

    @Test fun `a changed bit anywhere fails`() {
        val secret = "a".repeat(64)
        val key = bytes(TestSecp256k1.xOnly(secret))
        val message = ByteArray(32) { it.toByte() }
        val signature = bytes(TestSecp256k1.sign(secret, message))
        assertTrue(Bip340.verify(signature, message, key))
        fun flipped(b: ByteArray, bit: Int) = b.copyOf().also { it[bit / 8] = (it[bit / 8].toInt() xor (1 shl (bit % 8))).toByte() }
        for (bit in 0 until 512 step 37) assertFalse(Bip340.verify(flipped(signature, bit), message, key))
        for (bit in 0 until 256 step 37) {
            assertFalse(Bip340.verify(signature, flipped(message, bit), key))
            assertFalse(Bip340.verify(signature, message, flipped(key, bit)))
        }
        assertFalse(Bip340.verify(signature.copyOf(63), message, key))
        assertFalse(Bip340.verify(signature, message, key.copyOf(31)))
    }
}
