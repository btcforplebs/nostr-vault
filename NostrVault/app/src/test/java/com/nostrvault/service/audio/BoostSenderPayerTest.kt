package com.nostrvault.service.audio

import com.nostrvault.data.audio.AudioZapItem
import com.nostrvault.data.audio.BoostPlan
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.PostingAccount
import com.nostrvault.relay.HavenConfig
import com.nostrvault.service.LNURLPayResponse
import com.nostrvault.service.LNURLService
import com.nostrvault.service.NWCService
import com.nostrvault.service.NostrEvent
import com.nostrvault.service.NostrService
import com.nostrvault.service.WalletState
import com.nostrvault.service.NWCTimeoutException
import com.nostrvault.service.NWCWalletChangedException
import com.nostrvault.service.PayingWallet
import com.nostrvault.service.PendingZaps
import com.nostrvault.service.WalletPayments
import com.nostrvault.service.WalletStatus
import com.nostrvault.service.groups.FakePrefs
import com.nostrvault.ui.notification.NotificationManager
import io.mockk.coEvery
import io.mockk.coVerify
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.unmockkObject
import io.mockk.verify
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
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
    private val configStore = mockk<ConfigStore>()
    private val status = mockk<WalletStatus>()
    private val pills = mockk<NotificationManager>(relaxed = true)
    private val prefs = FakePrefs()
    private val sentZaps = mockk<com.nostrvault.service.SentZapLog>(relaxed = true)
    private var clock = 1_000L
    private val sender = sender()

    /** The app started afresh, on what is saved. */
    private fun sender() = BoostSender(
        nostr, configStore, nwc, status, pills, prefs,
        CoroutineScope(SupervisorJob() + Dispatchers.Unconfined), sentZaps,
    ) { clock }

    private val payment = BoostPlan.Payment(ValueStreamLedger.Recipient(address = "host@example.com", split = 100), sats = 21)
    private val context = BoostSender.Context(episode = "Ep 1", seconds = 61.0, message = "", item = AudioZapItem(), account = PostingAccount.Lock("npub-a", me))

    @Before fun setUp() {
        every { nostr.activeHexPubkey } returns me
        every { configStore.config } returns MutableStateFlow(HavenConfig())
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
        coVerify(exactly = 0) { nwc.payInvoice(any(), any(), any(), any()) }
    }

    @Test fun `an NWC-only boost pays with NWC`() = runBlocking {
        every { status.current() } returns WalletState(hasNWC = true, canSign = true)
        coEvery { nwc.payInvoice(any(), any(), any(), any()) } returns "preimage"
        val r = sender.send(listOf(payment), context)
        assertEquals(BoostSender.Result.Paid, r["host@example.com"])
        verify(exactly = 0) { sentZaps.paid(any(), any(), any()) } // a plain payment, not a zap
        coVerify(exactly = 1) { nwc.payInvoice("lnbc210n1p4fakabc", any(), any(), any()) }
    }

    @Test fun `a boost sent as a zap goes in the log of sent zaps`() = runBlocking {
        every { nostr.relayLists } returns MutableStateFlow(emptyMap())
        every { status.current() } returns WalletState(hasNWC = true, canSign = true)
        coEvery { LNURLService.resolveAddress(any()) } returns LNURLPayResponse(
            callback = "https://example.com/cb", maxSendable = 100_000_000_000, minSendable = 1_000,
            metadata = "[]", tag = "payRequest", allowsNostr = true,
        )
        coEvery { nostr.signEventAsync(any(), any(), any(), any(), any(), any(), any(), any(), any()) } returns
            com.nostrvault.service.NostrEvent(id = "f".repeat(64), pubkey = me, createdAt = 1, kind = 9734, tags = emptyList(), content = "", sig = "")
        coEvery { nwc.payInvoice(any(), any(), any(), any()) } returns "preimage"
        val r = sender.send(listOf(payment.copy(recipient = payment.recipient.copy(pubkey = "b".repeat(64)))), context)
        assertEquals(BoostSender.Result.Paid, r["host@example.com"])
        verify(exactly = 1) { sentZaps.paid(me, "lnbc210n1p4fakabc", 21) }
    }

    /** Now Playing closes when playback ends, and took a boost being sent with it. */
    @Test fun `closing the sheet neither stops a boost nor hides that it is on its way`() = runBlocking {
        every { status.current() } returns WalletState(hasNWC = true, canSign = true)
        val wallet = CompletableDeferred<String>()
        coEvery { nwc.payInvoice(any(), any(), any(), any()) } coAnswers { wallet.await() }
        val two = payment.copy(recipient = payment.recipient.copy(address = "two@example.com"))
        val sheet = launch(Dispatchers.Unconfined) { sender.start("boost:s", listOf(payment, two), context)!!.await() }
        sheet.cancelAndJoin()
        assertNull("opened again: asks first", sender.start("boost:s", listOf(payment), context))
        assertNotNull("another song doesn't", sender.start("boost:other", emptyList(), context))
        wallet.complete("preimage")
        coVerify(exactly = 2) { nwc.payInvoice(any(), any(), any(), any()) }
        verify { pills.showToast("Boost sent: 42 sats", any()) }
        assertNotNull("clearly paid: no question", sender.start("boost:s", emptyList(), context))
    }

    @Test fun `after an unclear answer another boost asks first, also when the app was closed`() = runBlocking {
        every { status.current() } returns WalletState(hasNWC = true, canSign = true)
        coEvery { nwc.payInvoice(any(), any(), any(), any()) } throws NWCTimeoutException()
        val r = sender.start("boost:s", listOf(payment), context)!!.await()
        assertEquals(BoostSender.Result.MayStillSettle, r["host@example.com"])
        verify { pills.showError(BoostSender.MAY_STILL_PAY, any(), any()) }
        clock += PendingZaps.PENDING_MS + 1
        assertNull("still asks after the zap window", sender.start("boost:s", listOf(payment), context))
        val restarted = sender()
        assertNull(restarted.start("boost:s", listOf(payment), context))
        coVerify(exactly = 1) { nwc.payInvoice(any(), any(), any(), any()) }
        coEvery { nwc.payInvoice(any(), any(), any(), any()) } returns "preimage"
        assertNotNull("asked and tapped again: it goes", restarted.start("boost:s", listOf(payment), context))
        assertNull("the first is still unclear", sender().start("boost:s", listOf(payment), context))
        clock += WalletPayments.KEEP_MS + 1
        assertNotNull("not for ever", sender().start("boost:s", emptyList(), context))
    }

    /** One of these dropped the rest of the boost without a word. */
    @Test fun `an interrupted payment doesn't stop the others and is always reported`() = runBlocking {
        every { status.current() } returns WalletState(hasNWC = true, canSign = true)
        fun to(n: String) = payment.copy(recipient = payment.recipient.copy(address = "$n@example.com"))
        val fine = LNURLService.resolveAddress("host@example.com")
        coEvery { LNURLService.resolveAddress("cancelled@example.com") } throws CancellationException("screen closed")
        coEvery { LNURLService.resolveAddress("broken@example.com") } returns fine
        every { status.current() } returnsMany listOf(
            WalletState(hasNWC = true, canSign = true), WalletState(hasNWC = true, canSign = true),
        ) andThenThrows IllegalStateException("unexpected") andThen WalletState(hasNWC = true, canSign = true)
        val r = sender.start("boost:s", listOf(to("one"), to("cancelled"), to("broken"), to("last")), context)!!.await()
        assertEquals(BoostSender.Result.Paid, r["one@example.com"])
        assertEquals(BoostSender.Result.Failed(BoostSender.STOPPED), r["cancelled@example.com"])
        assertEquals(BoostSender.Result.Failed(BoostSender.STOPPED), r["broken@example.com"])
        assertEquals(BoostSender.Result.Paid, r["last@example.com"])
        verify(exactly = 1) { pills.showError("Part of your boost wasn't sent: ${BoostSender.STOPPED}", any(), any()) }
    }

    @Test fun `interrupted once the wallet was asked, it may still pay`() = runBlocking {
        every { status.current() } returns WalletState(hasNWC = true, canSign = true)
        coEvery { nwc.payInvoice(any(), any(), any(), any()) } throws CancellationException("screen closed")
        val r = sender.start("boost:s", listOf(payment), context)!!.await()
        assertEquals(BoostSender.Result.MayStillSettle, r["host@example.com"])
        verify(exactly = 1) { pills.showError(BoostSender.MAY_STILL_PAY, any(), any()) }
        assertNull("the next one asks first", sender.start("boost:s", listOf(payment), context))
    }

    @Test fun `a signer closed with our screen doesn't stop the boost`() = runBlocking {
        every { status.current() } returns WalletState(hasNWC = true, canSign = true)
        coEvery { LNURLService.resolveAddress("zap@example.com") } returns LNURLPayResponse(
            callback = "https://example.com/cb", maxSendable = 100_000_000_000, minSendable = 1_000,
            metadata = "[]", tag = "payRequest", allowsNostr = true,
        )
        every { nostr.relayLists } returns MutableStateFlow(emptyMap())
        coEvery { nostr.signEventAsync(any(), any(), any(), any(), any(), any(), any(), any(), any()) } throws CancellationException("detached")
        val zap = BoostPlan.Payment(ValueStreamLedger.Recipient(address = "zap@example.com", split = 1, pubkey = "1".repeat(64)), sats = 21)
        val r = sender.start("boost:s", listOf(zap, payment), context)!!.await()
        assertEquals(BoostSender.Result.Failed(BoostSender.STOPPED), r["zap@example.com"])
        assertEquals(BoostSender.Result.Paid, r["host@example.com"])
        verify(exactly = 1) { pills.showError(any(), any(), any()) }
    }

    @Test fun `the sheet leaves the sending to the sender`() {
        val sheet = java.io.File("src/main/java/com/nostrvault/ui/screens/audio/BoostSheet.kt").readText()
        assertTrue("model.sender.start(" in sheet)
        assertFalse("sender.send(" in sheet)
    }

    /** The rest of a boost was signed by the account switched to while the first part was paid. */
    @Test fun `after an account switch no zap is signed as the other account`() = runBlocking {
        every { status.current() } returns WalletState(hasNWC = true, canSign = true)
        coEvery { LNURLService.resolveAddress(any()) } returns LNURLPayResponse(
            callback = "https://example.com/cb", maxSendable = 100_000_000_000, minSendable = 1_000,
            metadata = "[]", tag = "payRequest", allowsNostr = true,
        )
        every { nostr.relayLists } returns MutableStateFlow(emptyMap())
        var active = me
        val signers = mutableListOf<String>()
        // The real signer's rule: with a lock, only the locked account signs.
        coEvery { nostr.signEventAsync(any(), any(), any(), any(), any(), any(), any(), any(), any()) } answers {
            val lock = arg<PostingAccount.Lock?>(5)
            if (lock != null && lock.hex != active) throw PostingAccount.AccountChangedException()
            signers += active
            NostrEvent(id = "i", pubkey = active, createdAt = 1, kind = 9734, tags = emptyList(), content = "", sig = "s")
        }
        coEvery { nwc.payInvoice(any(), any(), any(), any()) } answers { active = "b".repeat(64); "preimage" }
        fun host(n: String, pubkey: String?) =
            BoostPlan.Payment(ValueStreamLedger.Recipient(address = "$n@example.com", split = 1, pubkey = pubkey), sats = 21)
        val r = sender.send(listOf(host("one", "1".repeat(64)), host("two", "2".repeat(64)), host("three", null)), context)
        assertEquals(listOf(me), signers)
        assertEquals(BoostSender.Result.Failed(BoostSender.ACCOUNT_CHANGED), r["two@example.com"])
        assertEquals("no signature, same wallet: still paid", BoostSender.Result.Paid, r["three@example.com"])
        coVerify(exactly = 2) { nwc.payInvoice(any(), any(), any(), any()) }
    }

    /** The rest of a boost was paid by the wallet linked while the first part was. */
    @Test fun `once the wallet is switched the rest isn't sent, also when it is switched back`() = runBlocking {
        every { status.current() } returns WalletState(hasNWC = true, canSign = true)
        val mine = HavenConfig(nwcURI = "nostr+walletconnect://mine")
        val config = MutableStateFlow(mine)
        every { configStore.config } returns config
        val paidBy = mutableListOf<PayingWallet?>()
        coEvery { nwc.payInvoice(any(), any(), any(), any()) } answers {
            paidBy += arg<PayingWallet?>(3)
            config.value = HavenConfig(nwcURI = "nostr+walletconnect://other")
            "preimage"
        }
        fun to(n: String) = payment.copy(recipient = payment.recipient.copy(address = "$n@example.com"))
        coEvery { LNURLService.resolveAddress("three@example.com") } answers { config.value = mine; throw CancellationException("no") }
        val r = sender.start("boost:s", listOf(to("one"), to("two"), to("three")), context)!!.await()
        assertEquals(BoostSender.Result.Paid, r["one@example.com"])
        assertEquals(BoostSender.Result.Failed(BoostSender.WALLET_CHANGED), r["two@example.com"])
        assertEquals(BoostSender.Result.Failed(BoostSender.WALLET_CHANGED), r["three@example.com"])
        assertTrue("the wallet from the tap", paidBy.single()!!.holds(mine))
        verify { pills.showError("Part of your boost wasn't sent: ${BoostSender.WALLET_CHANGED}", any(), any()) }
    }

    @Test fun `a wallet switched during a part's lookup leaves it unsent, and the rest`() = runBlocking {
        every { status.current() } returns WalletState(hasNWC = true, canSign = true)
        coEvery { nwc.payInvoice(any(), any(), any(), any()) } throws NWCWalletChangedException()
        fun to(n: String) = payment.copy(recipient = payment.recipient.copy(address = "$n@example.com"))
        val r = sender.start("boost:s", listOf(to("one"), to("two")), context)!!.await()
        assertEquals(List(2) { BoostSender.Result.Failed(BoostSender.WALLET_CHANGED) }, r.values.toList())
        coVerify(exactly = 1) { nwc.payInvoice(any(), any(), any(), any()) }
        assertNotNull("nothing is on its way", sender.start("boost:s", emptyList(), context))
    }
}
