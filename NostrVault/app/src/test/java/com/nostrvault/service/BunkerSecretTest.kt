package com.nostrvault.service

import com.nostrvault.relay.AccountBunkerConfig
import com.nostrvault.relay.HavenConfig
import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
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

    /** Tron's audit N7: a stored link keeps no spent secret, in the link or beside it. */
    @Test
    fun theStoredFormHasNoSecret() {
        val cfg = AccountBunkerConfig(bunkerURI = "bunker://$signer?relay=wss://r&secret=s1", secret = "s1", clientSecretKey = "c")
        assertEquals(AccountBunkerConfig(bunkerURI = "bunker://$signer?relay=wss://r", clientSecretKey = "c"), BunkerSecret.storedForm(cfg))
        val clean = AccountBunkerConfig(bunkerURI = "bunker://$signer?relay=wss://r", clientSecretKey = "c")
        assertSame(clean, BunkerSecret.storedForm(clean))
    }

    @Test
    fun aLoadedConfigLosesItsSpentSecretsOnly() {
        val dirty = HavenConfig(accountBunkerConfigs = mapOf(
            "npub1a" to AccountBunkerConfig(bunkerURI = "bunker://$signer?relay=wss://r&secret=s1"),
            "npub1b" to AccountBunkerConfig(bunkerURI = "bunker://$signer?relay=wss://q"),
        ))
        val out = BunkerSecret.storedForm(dirty)
        assertEquals("bunker://$signer?relay=wss://r", out.accountBunkerConfigs["npub1a"]!!.bunkerURI)
        assertEquals("bunker://$signer?relay=wss://q", out.accountBunkerConfigs["npub1b"]!!.bunkerURI)
        assertSame(out, BunkerSecret.storedForm(out))
    }
}
