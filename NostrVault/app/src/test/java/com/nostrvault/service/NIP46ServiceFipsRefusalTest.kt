package com.nostrvault.service

import com.nostrvault.fips.FipsSignerLink
import com.nostrvault.relay.AccountBunkerConfig
import com.nostrvault.setup.IdentityInput
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * This build has no FIPS route (master has): a FIPS signer link is refused with
 * "needs the newer build", and Go (which would dial its relay=) never gets it.
 * A relay link still logs in.
 */
class NIP46ServiceFipsRefusalTest {
    private val signer = "ab".repeat(32)
    private val user = "c".repeat(64)
    private val node = "npub1flm7qjj49h2uj72adtza5s5dytmu49c4mkfu4z4p9tewfcwhuy7s60nkut"
    private val fipsLinks = listOf(
        "bunker://$signer?fips=$node&fips_port=4846&secret=s1",
        // relay= beside a FIPS part: still never dialed.
        "bunker://$signer?relay=wss%3A%2F%2Fr.example&fips=$node&fips_port=4846&secret=s1",
        // broken FIPS part with a relay: refused the same way.
        "bunker://$signer?relay=wss://r.example&fips=$node&fips_port=0",
    )

    private class FakeBridge(val answersAs: String?) : NIP46Service.Bridge {
        val links = mutableListOf<String>()
        override fun connect(clientSecretKey: String, bunkerUrl: String): String? { links += bunkerUrl; return answersAs }
        override fun connectBackground(clientSecretKey: String, bunkerUrl: String): String? { links += bunkerUrl; return answersAs }
        override fun activate(signerPubkey: String): String? = null
        override fun drop(signerPubkey: String) {}
        override fun ping(): Int = 0
        override fun signWith(signerPubkey: String, eventJson: String): String? = null
    }

    @After fun reset() { NIP46Service.disconnectForTest() }

    @Test fun aRelayLinkLogsIn() = runBlocking {
        val fake = FakeBridge(user)
        NIP46Service.bridge = fake
        val link = "bunker://$signer?relay=wss://relay.example.com&secret=s1"
        assertEquals(user, NIP46Service.connectForAccount(AccountBunkerConfig(bunkerURI = link, signerPubkey = signer), user, pairing = true))
        assertEquals(listOf(link), fake.links)
        assertTrue(NIP46Service.isConnected.value)
    }

    @Test fun aFipsLinkIsRefusedAsNeedingTheNewerBuildAndNeverReachesGo() = runBlocking {
        for (link in fipsLinks) {
            val fake = FakeBridge(user)
            NIP46Service.bridge = fake
            val cfg = AccountBunkerConfig(bunkerURI = link, signerPubkey = signer)
            assertNull(link, NIP46Service.connectForAccount(cfg, user, pairing = true))
            assertEquals(FipsSignerLink.NEEDS_NEWER_BUILD, NIP46Service.lastError.value)
            assertFalse(NIP46Service.connectInBackground(cfg, user, pairing = true))
            assertTrue(link, fake.links.isEmpty())
            assertFalse(NIP46Service.isConnected.value)
            NIP46Service.disconnectForTest()
        }
        assertTrue(FipsSignerLink.NEEDS_NEWER_BUILD.contains("newer Nostr Vault build"))
        assertFalse(FipsSignerLink.NEEDS_NEWER_BUILD.contains("broken"))
    }

    @Test fun setupTakesAFipsLinkSoItCanSayWhy() {
        for (link in fipsLinks) assertTrue(link, IdentityInput.parse(link) is IdentityInput.RemoteSigner)
    }
}
