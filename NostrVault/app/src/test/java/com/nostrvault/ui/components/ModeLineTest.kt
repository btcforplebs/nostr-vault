package com.nostrvault.ui.components

import com.nostrvault.setup.IdentityInput
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The line under the key field, the same on sign-in and in Add Account. */
class ModeLineTest {
    private fun tone(raw: String, checksumOK: Boolean = true) = modeLine(IdentityInput.parse(raw), checksumOK)?.tone

    @Test fun `a public key or a name only reads`() {
        assertEquals(ModeTone.READ, tone("npub1abc"))
        assertEquals(ModeTone.READ, tone("alice@example.com"))
    }

    @Test fun `a key or a signer link can post`() {
        assertEquals(ModeTone.POST, tone("nsec1abc"))
        assertEquals(ModeTone.POST, tone("ncryptsec1abc"))
        assertEquals(ModeTone.POST, tone("bunker://${"a".repeat(64)}?relay=wss://r"))
    }

    @Test fun `a cut-off key, a hex key and anything else say what to paste`() {
        assertEquals("That doesn't look complete", modeLine(IdentityInput.parse("npub1abc"), false)?.title)
        assertEquals("That doesn't look complete", modeLine(IdentityInput.parse("nsec1abc"), false)?.title)
        assertEquals("Paste the npub or nsec version of this key.", modeLine(IdentityInput.HexKey, true)?.detail)
        assertEquals("Paste an npub, name@domain, nsec, or a bunker:// link.", modeLine(IdentityInput.Unrecognised, true)?.detail)
        assertEquals(ModeTone.ERROR, tone("hello"))
        assertNull(tone("  "))
    }

    /** Sign-in and Add Account both protect the screen by this check. */
    @Test fun `the screen is protected whenever the field shows an nsec`() {
        for (raw in listOf("nsec1abc", "  NSEC1ABC", "nostr:nsec1abc", "NOSTR:nsec1abc", "my key: nsec1abc")) {
            assertTrue(raw, identityFieldShowsSecret(raw))
        }
        for (raw in listOf("", "npub1abc", "nostr:npub1abc", "alice@example.com", "ncryptsec1abc", "bunker://${"a".repeat(64)}?relay=wss://r")) {
            assertFalse(raw, identityFieldShowsSecret(raw))
        }
    }
}
