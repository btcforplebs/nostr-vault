package com.nostrvault.ui.screens.browser

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The in-app browser opens only mailto:, tel: and nostr: in another app without asking (XSS check A1). */
class ExternalLinkTest {
    @Test
    fun `mailto tel and nostr open straight away`() {
        assertTrue(ExternalLink.opensDirectly("mailto:a@example.com"))
        assertTrue(ExternalLink.opensDirectly("tel:+15551234"))
        assertTrue(ExternalLink.opensDirectly("nostr:npub1abc"))
        assertTrue(ExternalLink.opensDirectly("NOSTR:npub1abc"))
        assertTrue(ExternalLink.opensDirectly("https://example.com"))
    }

    @Test
    fun `wallet connect and intent links ask first`() {
        for (u in listOf(
            "lightning:lnbc1xyz", "LIGHTNING:lnbc1xyz", "bitcoin:bc1qxyz?amount=1",
            "nostr+walletconnect://abc?relay=wss://r&secret=def", "nostrconnect://abc?relay=wss://r",
            "intent://pay#Intent;scheme=lightning;end", "market://details?id=x", "someapp:do",
        )) assertFalse(u, ExternalLink.opensDirectly(u))
    }

    @Test
    fun `nostr lookalikes ask first`() {
        assertFalse(ExternalLink.opensDirectly("nostr+walletconnect:x"))
        assertFalse(ExternalLink.opensDirectly("nostrconnect:x"))
        assertFalse(ExternalLink.opensDirectly("nostr.x:y"))
    }

    @Test
    fun `no readable scheme asks first`() {
        assertNull(ExternalLink.scheme(":x"))
        assertNull(ExternalLink.scheme("no scheme"))
        assertNull(ExternalLink.scheme("1abc:x"))
        assertNull(ExternalLink.scheme("we ird:x"))
        assertFalse(ExternalLink.opensDirectly("we ird:x"))
        assertFalse(ExternalLink.opensDirectly(""))
    }

    @Test
    fun `the dialog shows the whole link unless very long`() {
        assertEquals("lightning:lnbc1", ExternalLink.shown("lightning:lnbc1"))
        val long = "lightning:" + "q".repeat(1000)
        assertEquals(401, ExternalLink.shown(long).length)
        assertTrue(ExternalLink.shown(long).endsWith("…"))
    }
}
