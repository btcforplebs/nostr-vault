package com.nostrvault.service

import com.nostrvault.relay.HavenConfig
import com.nostrvault.service.cashu.ZapWallet
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The one wallet state every bolt reads (wallet plan §2d). */
class WalletStatusTest {

    private val hex = "a".repeat(64)
    private val nwc = "nostr+walletconnect://b?relay=wss%3A%2F%2Frelay.example&secret=c"

    private class Fakes {
        var cashu = false
        var stored: ZapWallet? = null
        var canSign = true
    }

    private fun status(
        config: MutableStateFlow<HavenConfig>,
        f: Fakes,
        active: MutableStateFlow<String> = MutableStateFlow(hex),
    ) = WalletStatus(
        config = config,
        activeAccountHex = active,
        activeHex = { active.value },
        cashuExists = { it == hex && f.cashu },
        storedPayer = { f.stored },
        canSign = { f.canSign },
        scope = CoroutineScope(Dispatchers.Unconfined),
    )

    @Test
    fun `payer is the only wallet there is, whatever was stored`() {
        assertNull(WalletStatus.payerFor(false, false, ZapWallet.CASHU))
        assertEquals(ZapWallet.NWC, WalletStatus.payerFor(true, false, ZapWallet.CASHU))
        assertEquals(ZapWallet.CASHU, WalletStatus.payerFor(false, true, ZapWallet.NWC))
    }

    @Test
    fun `with both wallets the stored choice pays, NWC when none`() {
        assertEquals(ZapWallet.CASHU, WalletStatus.payerFor(true, true, ZapWallet.CASHU))
        assertEquals(ZapWallet.NWC, WalletStatus.payerFor(true, true, null))
    }

    @Test
    fun `no wallet means no zaps even with the switch on`() {
        val config = MutableStateFlow(HavenConfig().withZapButtons(true))
        val s = status(config, Fakes()).current()
        assertFalse(s.hasWallet)
        assertFalse(s.canZap)
        assertNull(s.payer)
    }

    @Test
    fun `an NWC link, the switch and a signer make canZap`() {
        val config = MutableStateFlow(HavenConfig(nwcURI = nwc).withZapButtons(true))
        val f = Fakes()
        val st = status(config, f)
        assertTrue(st.current().canZap)
        assertEquals(ZapWallet.NWC, st.current().payer)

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
    fun `a Cashu wallet alone can zap once refresh sees it`() {
        val f = Fakes()
        val st = status(MutableStateFlow(HavenConfig().withZapButtons(true)), f)
        assertFalse(st.current().hasCashu)
        f.cashu = true
        st.refresh()
        assertTrue(st.current().hasCashu)
        assertTrue(st.current().canZap)
        assertEquals(ZapWallet.CASHU, st.current().payer)
    }

    @Test
    fun `a blank link is no wallet`() {
        val st = status(MutableStateFlow(HavenConfig(nwcURI = "  ").withZapButtons(true)), Fakes())
        assertFalse(st.current().hasNWC)
    }

    @Test
    fun `an account switch that lands after the config write still recomputes`() {
        val f = Fakes().apply { cashu = true }
        val other = "b".repeat(64)
        val config = MutableStateFlow(HavenConfig().withZapButtons(true))
        val active = MutableStateFlow(other)
        val st = status(config, f, active)
        assertFalse(st.current().hasCashu)
        // ConfigStore writes the config first, then the hex: only the hex moves here.
        active.value = hex
        assertTrue(st.current().hasCashu)
    }
}
