package com.nostrvault.service

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** M10: the NWC link's lud16 offered as the profile lightning address. Same rules as Apple's WalletLightningAddressTests. */
class WalletLightningAddressTest {
    private val secret = "a".repeat(64)
    private val pub = "b".repeat(64)
    private fun link(extra: String = "") = "nostr+walletconnect://$pub?relay=wss%3A%2F%2Frelay.getalby.com%2Fv1&secret=$secret$extra"

    @Test fun readsZeusAddressLowercased() {
        assertEquals("tao@zeuspay.com", WalletLightningAddress.fromLink(link("&lud16=Tao@ZeusPay.com")))
    }

    @Test fun decodesPercentEncodedAt() {
        assertEquals("tao@zeuspay.com", WalletLightningAddress.fromLink(link("&lud16=tao%40zeuspay.com")))
    }

    @Test fun noAddressOrBadOnes() {
        assertNull(WalletLightningAddress.fromLink(link()))
        assertNull(WalletLightningAddress.fromLink(link("&lud16=")))
        assertNull(WalletLightningAddress.fromLink(link("&lud16=notanaddress")))
        assertNull(WalletLightningAddress.fromLink(link("&lud16=a@b")))
        assertNull(WalletLightningAddress.fromLink(link("&lud16=a@.com")))
        assertNull(WalletLightningAddress.fromLink(link("&lud16=a%20b@c.com")))
        assertNull(WalletLightningAddress.fromLink("https://x.com/?lud16=a@b.com"))
        assertNull(WalletLightningAddress.fromLink(null))
    }

    @Test fun acceptsNoSlashSchemeAndAnyKeyCase() {
        assertEquals("a@b.com", WalletLightningAddress.fromLink("nostr+walletconnect:$pub?secret=$secret&LUD16=a@b.com"))
    }

    @Test fun isAddressRules() {
        assertTrue(WalletLightningAddress.isAddress("name@domain.tld"))
        assertFalse(WalletLightningAddress.isAddress("@domain.tld"))
        assertFalse(WalletLightningAddress.isAddress("a@b@c.d"))
        assertFalse(WalletLightningAddress.isAddress("a@domain."))
    }

    @Test fun offerHiddenWhenProfileAlreadyHasItOrDismissed() {
        val uri = link("&lud16=tao@zeuspay.com")
        assertEquals("tao@zeuspay.com", WalletLightningAddress.offer(uri, null, emptySet(), "ABC"))
        assertEquals("tao@zeuspay.com", WalletLightningAddress.offer(uri, "old@wos.com", emptySet(), "abc"))
        assertNull(WalletLightningAddress.offer(uri, " Tao@ZeusPay.com ", emptySet(), "abc"))
        val key = WalletLightningAddress.dismissKey("ABC", "tao@zeuspay.com")
        assertEquals("abc|tao@zeuspay.com", key)
        assertNull(WalletLightningAddress.offer(uri, null, setOf(key), "abc"))
        // Not now covers only that address on that account.
        assertEquals("tao@zeuspay.com", WalletLightningAddress.offer(uri, null, setOf(key), "def"))
        assertEquals("x@zeuspay.com", WalletLightningAddress.offer(link("&lud16=x@zeuspay.com"), null, setOf(key), "abc"))
        assertNull(WalletLightningAddress.offer(uri, null, emptySet(), ""))
    }

    @Test fun wordsMatchApple() {
        assertEquals(
            "Your wallet link came with the lightning address a@b.com. Put it on your profile so zaps to you land in this wallet. Nothing changes until you tap Use it.",
            WalletLightningAddress.message("a@b.com", null),
        )
        assertEquals(
            "Your wallet link came with the lightning address a@b.com. Put it on your profile so zaps to you land in this wallet. It replaces old@c.com. Nothing changes until you tap Use it.",
            WalletLightningAddress.message("a@b.com", " old@c.com "),
        )
        assertEquals("a@b.com is your lightning address now.", WalletLightningAddress.saved("a@b.com"))
        assertEquals("Receive zaps in this wallet?", WalletLightningAddress.TITLE)
    }

    @Test
    fun fieldDoneLineSaysRemovedForEmpty() {
        assertEquals("me@zeus.example is your lightning address now.", WalletLightningAddress.fieldSaved("me@zeus.example"))
        assertEquals(WalletLightningAddress.FIELD_CLEARED, WalletLightningAddress.fieldSaved(""))
    }
}
