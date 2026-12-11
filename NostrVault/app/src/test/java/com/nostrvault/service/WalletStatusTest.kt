package com.nostrvault.service

import com.nostrvault.relay.HavenConfig
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The one wallet state every bolt reads (wallet plan §2d). */
class WalletStatusTest {

    private val hex = "a".repeat(64)
    private val nwc = "nostr+walletconnect://b?relay=wss%3A%2F%2Frelay.example&secret=c"

    private class Fakes {
        var canSign = true
    }

    private fun status(
        config: MutableStateFlow<HavenConfig>,
        f: Fakes,
        active: MutableStateFlow<String> = MutableStateFlow(hex),
    ) = WalletStatus(
        config = config,
        activeAccountHex = active,
        canSign = { f.canSign },
        scope = CoroutineScope(Dispatchers.Unconfined),
    )

    @Test
    fun `no wallet means no zaps even with the switch on`() {
        val config = MutableStateFlow(HavenConfig().withZapButtons(true))
        val s = status(config, Fakes()).current()
        assertFalse(s.hasWallet)
        assertFalse(s.canZap)
    }

    @Test
    fun `an NWC link, the switch and a signer make canZap`() {
        val config = MutableStateFlow(HavenConfig(nwcURI = nwc).withZapButtons(true))
        val f = Fakes()
        val st = status(config, f)
        assertTrue(st.current().canZap)
        assertTrue(st.current().hasNWC)

        config.value = config.value.withZapButtons(false)
        assertFalse(st.current().canZap)
    }

    @Test
    fun `a read-only account can't zap`() {
        val f = Fakes().apply { canSign = false }
        val st = status(MutableStateFlow(HavenConfig(nwcURI = nwc).withZapButtons(true)), f)
        assertTrue(st.current().hasWallet)
        assertFalse(st.current().canZap)
    }

    @Test
    fun `a blank link is no wallet`() {
        val st = status(MutableStateFlow(HavenConfig(nwcURI = "  ").withZapButtons(true)), Fakes())
        assertFalse(st.current().hasNWC)
    }

    @Test
    fun `there is no wallet without an NWC link`() {
        val st = status(MutableStateFlow(HavenConfig().withZapButtons(true)), Fakes())
        assertFalse(st.current().hasWallet)
        assertFalse(st.current().canZap)
    }
}
