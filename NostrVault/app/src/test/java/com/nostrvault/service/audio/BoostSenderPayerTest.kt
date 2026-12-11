package com.nostrvault.service.audio

import com.nostrvault.data.audio.AudioZapItem
import com.nostrvault.data.audio.BoostPlan
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.service.LNURLPayResponse
import com.nostrvault.service.LNURLService
import com.nostrvault.service.NWCService
import com.nostrvault.service.NostrService
import com.nostrvault.service.WalletState
import com.nostrvault.service.WalletStatus
import io.mockk.coEvery
import io.mockk.coVerify
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.unmockkObject
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Test

/**
 * Boosts pay through the linked NWC wallet ([WalletStatus]); with no wallet
 * nothing is looked up or sent.
 */
class BoostSenderPayerTest {
    private val me = "a".repeat(64)
    private val nostr = mockk<NostrService>(relaxed = true)
    private val nwc = mockk<NWCService>(relaxed = true)
    private val status = mockk<WalletStatus>()
    private val sender = BoostSender(nostr, mockk<ConfigStore>(relaxed = true), nwc, status)

    private val payment = BoostPlan.Payment(ValueStreamLedger.Recipient(address = "host@example.com", split = 100), sats = 21)
    private val context = BoostSender.Context(episode = "Ep 1", seconds = 61.0, message = "", item = AudioZapItem())

    @Before fun setUp() {
        every { nostr.activeHexPubkey } returns me
        mockkObject(LNURLService)
        coEvery { LNURLService.resolveAddress(any()) } returns LNURLPayResponse(
            callback = "https://example.com/cb", maxSendable = 100_000_000_000, minSendable = 1_000,
            metadata = "[]", tag = "payRequest",
        )
        coEvery { LNURLService.fetchInvoice(any(), any(), any(), any()) } returns "lnbc210n1p4fakabc"
    }

    @After fun tearDown() { unmockkObject(LNURLService) }

    @Test fun `with no wallet nothing is looked up or paid`() = runBlocking {
        every { status.current() } returns WalletState()
        val r = sender.send(listOf(payment), context)
        assertEquals(BoostSender.Result.Failed(BoostSender.NO_WALLET), r["host@example.com"])
        coVerify(exactly = 0) { LNURLService.resolveAddress(any()) }
        coVerify(exactly = 0) { nwc.payInvoice(any()) }
    }

    @Test fun `an NWC-only boost pays with NWC`() = runBlocking {
        every { status.current() } returns WalletState(hasNWC = true, canSign = true)
        coEvery { nwc.payInvoice(any()) } returns "preimage"
        val r = sender.send(listOf(payment), context)
        assertEquals(BoostSender.Result.Paid, r["host@example.com"])
        coVerify(exactly = 1) { nwc.payInvoice("lnbc210n1p4fakabc") }
    }
}
