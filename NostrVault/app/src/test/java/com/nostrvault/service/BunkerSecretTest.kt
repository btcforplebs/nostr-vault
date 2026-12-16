package com.nostrvault.service

import org.junit.Assert.assertEquals
import org.junit.Test

class BunkerSecretTest {
    private val signer = "a".repeat(64)

    @Test
    fun dropsOnlyTheSecret() {
        assertEquals(
            "bunker://$signer?relay=wss%3A%2F%2Fr.example&fips_port=4846",
            BunkerSecret.withoutSecret("bunker://$signer?relay=wss%3A%2F%2Fr.example&secret=s1&fips_port=4846"),
        )
    }

    @Test
    fun anEncodedSecretKeyGoesToo() {
        assertEquals("bunker://$signer?relay=wss://r", BunkerSecret.withoutSecret("bunker://$signer?%73ecret=s1&relay=wss://r&secret=s2"))
    }

    @Test
    fun aLinkWithNothingLeftHasNoQuestionMark() {
        assertEquals("bunker://$signer", BunkerSecret.withoutSecret("bunker://$signer?secret=s1"))
        assertEquals("bunker://$signer", BunkerSecret.withoutSecret("bunker://$signer"))
    }
}
