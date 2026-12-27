package com.nostrvault.service

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.relay.HavenConfig
import io.mockk.coEvery
import io.mockk.coVerify
import io.mockk.every
import io.mockk.just
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.mockkStatic
import io.mockk.runs
import io.mockk.unmockkObject
import io.mockk.unmockkStatic
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * D-W2: a zap asks WalletStatus whether a wallet is linked, not "is an NWC
 * link saved", and pays through NWC; no wallet refuses before any network call.
 */
class ZapSendServicePayerTest {
    private val author = "a".repeat(64)
    private val me = "b".repeat(64)
    private val nostr = mockk<NostrService>(relaxed = true)
    private val nwc = mockk<NWCService>(relaxed = true)
    private val config = mockk<ConfigStore>()
    private val feed = mockk<FeedService>(relaxed = true)
    private val wallet = mockk<WalletStatus>()
    private val service = ZapSendService(nostr, nwc, config, feed, mockk(relaxed = true), wallet)

    @Before fun setUp() {
        every { nostr.activeHexPubkey } returns me
        every { nostr.profiles } returns MutableStateFlow(mapOf(author to FeedProfile(pubkey = author, lud16 = "bob@example.com")))
        mockkObject(LNURLService)
        coEvery { LNURLService.resolveAddress(any()) } returns LNURLPayResponse(
            callback = "https://example.com/cb", maxSendable = 100_000_000_000, minSendable = 1_000,
            metadata = "[]", tag = "payRequest",
        )
        coEvery { LNURLService.fetchInvoice(any(), any(), any(), any()) } returns "lnbc210n1pjunk"
        coEvery { nwc.payInvoice(any(), any(), any(), any()) } returns "preimage"
        mockkStatic(FEED_ACTIONS)
        every { feed.zapNote(any(), any()) } just runs
    }

    @After fun tearDown() {
        unmockkObject(LNURLService)
        unmockkStatic(FEED_ACTIONS)
    }

    private fun given(nwcURI: String?, state: WalletState) {
        every { config.config } returns MutableStateFlow(HavenConfig(nwcURI = nwcURI))
        every { wallet.current() } returns state
    }

    @Test fun aLinkedNwcWalletPays() = runBlocking {
        given("nostr+walletconnect://x", WalletState(hasNWC = true, zapButtonsOn = true, canSign = true))
        assertTrue(service.zapNote("e".repeat(64), author, 21).isSuccess)
        coVerify(exactly = 1) { nwc.payInvoice("lnbc210n1pjunk", any(), any(), any()) }
    }

    @Test fun noWalletIsRefusedBeforeAnyNetworkCall() = runBlocking {
        // A stale NWC link in config doesn't count: WalletStatus says there is no wallet.
        given("nostr+walletconnect://x", WalletState())
        assertTrue(service.zapNote("e".repeat(64), author, 21).exceptionOrNull() is ZapSendService.ZapError.NoWallet)
        coVerify(exactly = 0) { LNURLService.resolveAddress(any()) }
        coVerify(exactly = 0) { nwc.payInvoice(any(), any(), any(), any()) }
    }

    @Test fun hasZapWalletFallsBackToTheNwcLinkOnlyWithoutStatus() {
        assertTrue(hasZapWallet(null, "nostr+walletconnect://x"))
        assertFalse(hasZapWallet(null, " "))
        assertFalse(hasZapWallet(WalletState(hasNWC = false), "nostr+walletconnect://x"))
        assertTrue(hasZapWallet(WalletState(hasNWC = true), null))
    }

    private companion object {
        const val FEED_ACTIONS = "com.nostrvault.service.FeedServiceEngagementActionsKt"
    }
}
