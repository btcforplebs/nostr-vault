package com.nostrvault.service

import com.nostrvault.relay.AccountBunkerConfig
import org.junit.Assert.assertEquals
import org.junit.Test

/** The signer key read from a bunker link's text: what java.net.URI gave for every normal link, and Go files it by. */
class NIP46SignerKeyTest {
    private val stored = "f".repeat(64)
    private fun key(uri: String) = NIP46Service.signerKey(AccountBunkerConfig(bunkerURI = uri, signerPubkey = stored))
    private val signers = listOf("a".repeat(64), "1".repeat(64), "0a".repeat(32), "9f3c".repeat(16), "AB".repeat(32))

    @Test fun `normal links give the same key as before`() {
        for (signer in signers) {
            for (uri in listOf(
                "bunker://$signer?relay=wss://relay.example.com",
                "bunker://$signer?relay=wss%3A%2F%2Frelay.example.com%3A7777%2Fpath&secret=abc%20d",
                "bunker://$signer?relay=wss://a.example&relay=wss://b.example/x?y=z&secret=u@v:w",
                "bunker://$signer/?relay=wss://r.example",
                "bunker://$signer",
                "bunker://$signer?fips=npub1x&fips_addr=192.168.1.2:80&fips_addr=[fd00::1]:80",
            )) {
                assertEquals(uri, java.net.URI(uri).host ?: stored, key(uri))
                assertEquals(uri, signer, key(uri))
            }
        }
    }

    @Test fun `text java's URI refuses still names its signer`() {
        for (signer in signers) for (odd in listOf("name=50%", "name=my phone", "name=a|b", "name=%zz")) {
            assertEquals(signer, key("bunker://$signer?relay=wss://r.example&$odd"))
        }
    }

    @Test fun `without a link the stored key is used`() {
        assertEquals(stored, key(""))
        assertEquals(stored, key("bunker:" + "a".repeat(64)))
        assertEquals(stored, key("bunker://?relay=wss://r.example"))
    }
}
