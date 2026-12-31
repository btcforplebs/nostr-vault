package com.nostrvault.service

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.PostingAccount
import com.nostrvault.relay.HavenConfig
import com.nostrvault.ui.notification.NotificationManager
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
import io.mockk.verify
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * RESEARCH/NV_MINIBITS_ZAP_REVIEW_2026_11_19.md fixes 1-3 (Logen 4f097fe0):
 * an unconfirmed zap is not a failed one, its receipt confirms it, and a
 * second zap on a pending note asks first.
 */
class ZapConfirmTest {
    private val invoice = "lnbc210n1pjunk"

    private fun receipt(bolt11: String, kind: Int = 9735): JsonObject = Json.parseToJsonElement(
        """{"kind":$kind,"pubkey":"${"b".repeat(64)}","tags":[["p","${"a".repeat(64)}"],["bolt11","$bolt11"],["description","{}"]]}""",
    ).jsonObject

    // ── Pure rules ──

    @Test fun `only a receipt for the exact invoice counts`() {
        assertTrue(ZapConfirm.receiptPaysInvoice(receipt(invoice), invoice))
        assertTrue("bech32 is case-insensitive", ZapConfirm.receiptPaysInvoice(receipt(invoice.uppercase()), invoice))
        assertFalse(ZapConfirm.receiptPaysInvoice(receipt("lnbc210n1pother"), invoice))
        assertFalse("not a receipt", ZapConfirm.receiptPaysInvoice(receipt(invoice, kind = 1), invoice))
    }

    @Test fun `the receipt filter asks for this note's receipts since just before the request`() {
        val f = Json.parseToJsonElement(ZapConfirm.receiptFilter("a".repeat(64), "e".repeat(64), 1_000)).jsonObject
        assertEquals("[9735]", f["kinds"].toString())
        assertEquals("[\"${"e".repeat(64)}\"]", f["#e"].toString())
        assertEquals("940", f["since"].toString())
        val profileZap = Json.parseToJsonElement(ZapConfirm.receiptFilter("a".repeat(64), "", 1_000)).jsonObject
        assertFalse(profileZap.containsKey("#e"))
    }

    @Test fun `the wallet gets 90 s, the same as the iPhone`() {
        assertEquals(90_000L, ZapConfirm.WALLET_WAIT_MS)
    }

    @Test fun `a pending note asks once, and a second tap soon after goes through`() {
        var now = 0L
        val pending = PendingZaps { now }
        assertNotNull(pending.claim("n"))
        now = 5_000
        assertNull("asks first", pending.claim("n"))
        now = 10_000
        assertNotNull("the second tap sends another", pending.claim("n"))
        now = 20_000
        assertNull(pending.claim("n"))
        now = 20_000 + PendingZaps.CONFIRM_MS + 1
        assertNull("too late a tap asks again", pending.claim("n"))
    }

    @Test fun `a pending zap stops counting once it ends or runs out`() {
        var now = 0L
        val pending = PendingZaps { now }
        pending.claim("n")!!.run { answered(); end() }
        assertFalse(pending.isPending("n"))
        assertNotNull(pending.claim("n"))
        pending.claim("m")!!.answered()
        assertNotNull("other notes are not held", pending.claim("other"))
        now = PendingZaps.PENDING_MS + 1
        assertNotNull(pending.claim("m"))
    }

    @Test fun `a second confirmed zap on a note stays pending when the first one ends`() {
        var now = 0L
        val pending = PendingZaps { now }
        val first = pending.claim("n")!!
        assertNull(pending.claim("n"))
        val second = pending.claim("n")!!
        first.answered()
        first.end()
        assertTrue("the second is still paying", pending.isPending("n"))
        now = 20_000
        assertNull("a third tap is asked first", pending.claim("n"))
        second.answered()
        second.end()
        assertFalse(pending.isPending("n"))
    }

    /** Tron's review of #4125: one zap ending forgot the other, so the next tap paid without asking. */
    @Test fun `a second zap that ends leaves an unconfirmed first one pending for its own time`() {
        var now = 0L
        val pending = PendingZaps { now }
        pending.claim("n")!!.answered()
        now = 5_000
        assertNull(pending.claim("n"))
        pending.claim("n")!!.run { answered(); end() }
        assertNull("the first may still arrive", pending.claim("n"))
        now = PendingZaps.PENDING_MS
        assertTrue(pending.isPending("n"))
        now += 1
        assertFalse("the second one's answer doesn't extend it", pending.isPending("n"))
    }

    @Test fun `a zap whose wallet hasn't answered stays pending past the window`() {
        var now = 0L
        val pending = PendingZaps { now }
        val zap = pending.claim("n")!!
        now = PendingZaps.PENDING_MS + 60_000
        assertTrue("still paying", pending.isPending("n"))
        assertNull("a tap is asked first", pending.claim("n"))
        zap.answered()
        now += PendingZaps.PENDING_MS
        assertTrue("the window runs from the answer", pending.isPending("n"))
        now += 1
        assertFalse(pending.isPending("n"))
        assertNotNull(pending.claim("n"))
    }

    // ── The zap flow ──

    private val author = "a".repeat(64)
    private val noteId = "e".repeat(64)
    private val nostr = mockk<NostrService>(relaxed = true)
    private val nwc = mockk<NWCService>(relaxed = true)
    private val config = mockk<ConfigStore>()
    private val feed = mockk<FeedService>(relaxed = true)
    private val notifications = mockk<NotificationManager>(relaxed = true)
    private val sentZaps = mockk<SentZapLog>(relaxed = true)
    private val service = ZapSendService(nostr, nwc, config, feed, notifications, sentZaps = sentZaps)

    @Before fun setUp() {
        every { config.config } returns MutableStateFlow(
            HavenConfig(nwcURI = "nostr+walletconnect://x", feedRelays = listOf("wss://relay.example")),
        )
        every { nostr.profiles } returns MutableStateFlow(mapOf(author to FeedProfile(pubkey = author, lud16 = "bob@example.com")))
        every { nostr.relayLists } returns MutableStateFlow(mapOf(author to listOf("wss://inbox.example")))
        mockkObject(LNURLService)
        coEvery { LNURLService.resolveAddress(any()) } returns LNURLPayResponse(
            callback = "https://example.com/cb", maxSendable = 100_000_000_000, minSendable = 1_000,
            metadata = "[]", tag = "payRequest", allowsNostr = true,
        )
        coEvery { LNURLService.fetchInvoice(any(), any(), any(), any()) } returns invoice
        mockkStatic(FEED_ACTIONS)
        every { feed.zapNote(any(), any()) } just runs
    }

    @After fun tearDown() {
        unmockkObject(LNURLService)
        unmockkStatic(FEED_ACTIONS)
    }

    private companion object {
        const val FEED_ACTIONS = "com.nostrvault.service.FeedServiceEngagementActionsKt"
    }

    @Test fun `the receipt arriving before the wallet answers is a paid zap`() = runBlocking {
        coEvery { nwc.payInvoice(any(), any(), any(), any()) } coAnswers { delay(60_000); "late" }
        coEvery { nostr.queryRawEvents(any(), any(), any(), any(), any()) } returns listOf(receipt(invoice))
        val result = service.zapNote(noteId, author, 21)
        assertTrue(result.isSuccess)
        verify(exactly = 1) { feed.zapNote(noteId, 21) }
        verify(exactly = 1) { sentZaps.paid(any(), invoice, 21) }
        // The signed zap request goes along with the payment (NIP-47 metadata.nostr).
        coVerify(exactly = 1) { nwc.payInvoice(invoice, match { it != null }, any(), any()) }
    }

    @Test fun `a wallet that never answers is may-still-arrive, not failed, and a late receipt lights the bolt`() = runBlocking {
        coEvery { nwc.payInvoice(any(), any(), any(), any()) } throws NWCTimeoutException()
        var asks = 0
        coEvery { nostr.queryRawEvents(any(), any(), any(), any(), any()) } coAnswers {
            asks++
            if (asks > 1) listOf(receipt(invoice)) else emptyList()
        }
        val result = service.zapNote(noteId, author, 21)
        assertTrue(result.exceptionOrNull() is ZapSendService.ZapError.MayStillArrive)
        verify(timeout = 15_000, exactly = 1) { feed.zapNote(noteId, 21) }
        verify(timeout = 5_000) { notifications.zapConfirmedLater(any(), 21) }
        verify(exactly = 1) { sentZaps.paid(any(), invoice, 21) }
    }

    @Test fun `no preimage and no receipt stays may-still-arrive and lights nothing`() = runBlocking {
        coEvery { nwc.payInvoice(any(), any(), any(), any()) } throws NWCNoPreimageException()
        coEvery { nostr.queryRawEvents(any(), any(), any(), any(), any()) } returns listOf(receipt("lnbc210n1pother"))
        val result = service.zapNote(noteId, author, 21)
        assertTrue(result.exceptionOrNull() is ZapSendService.ZapError.MayStillArrive)
        verify(exactly = 0) { feed.zapNote(any(), any()) }
        verify(exactly = 0) { sentZaps.paid(any(), any(), any()) }
    }

    @Test fun `zapping a note with one pending asks first, then a second tap pays again`() = runBlocking {
        coEvery { nwc.payInvoice(any(), any(), any(), any()) } throws NWCTimeoutException()
        coEvery { nostr.queryRawEvents(any(), any(), any(), any(), any()) } returns emptyList()
        service.zapNote(noteId, author, 21)
        val asked = service.zapNote(noteId, author, 21)
        assertTrue(asked.exceptionOrNull() is ZapSendService.ZapError.StillPending)
        coVerify(exactly = 1) { nwc.payInvoice(any(), any(), any(), any()) }
        service.zapNote(noteId, author, 21)
        coVerify(exactly = 2) { nwc.payInvoice(any(), any(), any(), any()) }
    }

    /** Zeus 13.2.6 on LogePhone, 2026-12-31: its mint said 429, Zeus answered INVALID_INVOICE. */
    private val zeusRateLimit = NWCWalletException(
        "INVALID_INVOICE", "Http transport error Some(429): {\"detail\":\"Rate limit exceeded.\"}",
    )

    @Test fun `a wallet error that may still settle shows the wallet's words and keeps the note held`() = runBlocking {
        coEvery { nwc.payInvoice(any(), any(), any(), any()) } throws zeusRateLimit
        coEvery { nostr.queryRawEvents(any(), any(), any(), any(), any()) } returns emptyList()
        val result = service.zapNote(noteId, author, 21)
        val e = result.exceptionOrNull()
        assertTrue("INVALID_INVOICE is not refused: Zeus also says it for a payment in progress", e is ZapSendService.ZapError.MayStillArrive)
        assertEquals("Your wallet said: Rate limit exceeded", e!!.message)
        assertTrue(service.pendingZaps.isPending(noteId))
        assertTrue(service.zapNote(noteId, author, 21).exceptionOrNull() is ZapSendService.ZapError.StillPending)
        verify(exactly = 0) { notifications.zapNeverArrived(any(), any(), any()) }
    }

    @Test fun `a receipt after a wallet error still lights the bolt`() = runBlocking {
        coEvery { nwc.payInvoice(any(), any(), any(), any()) } throws zeusRateLimit
        var asks = 0
        coEvery { nostr.queryRawEvents(any(), any(), any(), any(), any()) } coAnswers {
            asks++
            if (asks > 1) listOf(receipt(invoice)) else emptyList()
        }
        assertTrue(service.zapNote(noteId, author, 21).exceptionOrNull() is ZapSendService.ZapError.MayStillArrive)
        verify(timeout = 15_000, exactly = 1) { feed.zapNote(noteId, 21) }
        verify(timeout = 5_000) { notifications.zapConfirmedLater(any(), 21) }
        verify(exactly = 0) { notifications.zapNotConfirmed(any()) }
    }

    @Test fun `a wallet that answered with an error is given up on after a minute`() {
        assertEquals(60_000L, ZapConfirm.ERROR_RECEIPT_WATCH_MS)
        assertTrue(ZapConfirm.ERROR_RECEIPT_WATCH_MS < PendingZaps.PENDING_MS)
    }

    @Test fun `a wallet error is still a failure, and the note is not held`() = runBlocking {
        coEvery { nwc.payInvoice(any(), any(), any(), any()) } throws NWCNotSentException("No relay")
        coEvery { nostr.queryRawEvents(any(), any(), any(), any(), any()) } returns emptyList()
        val result = service.zapNote(noteId, author, 21)
        assertTrue(result.exceptionOrNull() is ZapSendService.ZapError.PaymentFailed)
        assertFalse(service.pendingZaps.isPending(noteId))
        verify(exactly = 0) { sentZaps.paid(any(), any(), any()) }
    }

    /** An unconfirmed zap, then a confirmed second one that ends by [second]. Returns the third tap's answer. */
    private fun thirdTapAfter(second: () -> Unit): Throwable? = runBlocking {
        coEvery { nwc.payInvoice(any(), any(), any(), any()) } throws NWCTimeoutException()
        coEvery { nostr.queryRawEvents(any(), any(), any(), any(), any()) } returns emptyList()
        service.zapNote(noteId, author, 21)
        assertTrue(service.zapNote(noteId, author, 21).exceptionOrNull() is ZapSendService.ZapError.StillPending)
        second()
        service.zapNote(noteId, author, 21)
        service.zapNote(noteId, author, 21).exceptionOrNull().also { coVerify(exactly = 2) { nwc.payInvoice(any(), any(), any(), any()) } }
    }

    @Test fun `a refused second zap leaves the unconfirmed first one asked about`() {
        val third = thirdTapAfter { coEvery { nwc.payInvoice(any(), any(), any(), any()) } throws NWCWalletException("INSUFFICIENT_BALANCE", "low") }
        assertTrue(third is ZapSendService.ZapError.StillPending)
    }

    @Test fun `a paid second zap leaves the unconfirmed first one asked about`() {
        val third = thirdTapAfter { coEvery { nwc.payInvoice(any(), any(), any(), any()) } returns "preimage" }
        assertTrue(third is ZapSendService.ZapError.StillPending)
    }

    // ── Pending from the first tap (AN1 bug 3) ──

    @Test fun `a second tap while the first is still looking up the address pays once`() = runBlocking {
        coEvery { LNURLService.resolveAddress(any()) } coAnswers {
            delay(300)
            LNURLPayResponse(callback = "https://example.com/cb", maxSendable = 100_000_000_000, minSendable = 1_000, metadata = "[]", tag = "payRequest")
        }
        val first = async { service.zapNote(noteId, author, 21) }
        delay(100)
        val second = service.zapNote(noteId, author, 21)
        assertTrue(second.exceptionOrNull() is ZapSendService.ZapError.StillPending)
        assertTrue(first.await().isSuccess)
        coVerify(exactly = 1) { nwc.payInvoice(any(), any(), any(), any()) }
    }

    @Test fun `a zap that fails before the wallet is asked can be tried again at once`() = runBlocking {
        coEvery { LNURLService.fetchInvoice(any(), any(), any(), any()) } throws java.io.IOException("down")
        assertTrue(service.zapNote(noteId, author, 21).exceptionOrNull() is ZapSendService.ZapError.InvoiceFailed)
        assertFalse(service.pendingZaps.isPending(noteId))
        coEvery { LNURLService.fetchInvoice(any(), any(), any(), any()) } returns invoice
        coEvery { nostr.queryRawEvents(any(), any(), any(), any(), any()) } returns emptyList()
        assertTrue(service.zapNote(noteId, author, 21).isSuccess)
        coVerify(exactly = 1) { nwc.payInvoice(any(), any(), any(), any()) }
    }

    @Test fun `a zap cancelled before the wallet is asked leaves the note free`() = runBlocking {
        coEvery { LNURLService.fetchInvoice(any(), any(), any(), any()) } coAnswers { delay(60_000); invoice }
        val job = async { service.zapNote(noteId, author, 21) }
        withTimeout(5_000) { while (!service.pendingZaps.isPending(noteId)) delay(10) }
        job.cancelAndJoin()
        assertFalse(service.pendingZaps.isPending(noteId))
    }

    @Test fun `a confirmed second zap that never reached the wallet leaves the first one pending`() {
        val pending = PendingZaps { 0L }
        pending.claim("n")!!.answered() // unconfirmed: its receipt is being watched
        assertNull("asks first", pending.claim("n"))
        pending.claim("n")!!.release()
        assertNull("the first may still arrive", pending.claim("n"))
    }

    @Test fun `an old question is not an answer for a later zap`() {
        val pending = PendingZaps { 0L }
        val first = pending.claim("n")!!
        assertNull(pending.claim("n"))
        first.release()
        assertNotNull("failed, so free again", pending.claim("n"))
        assertNull("a tap on the new one is asked first", pending.claim("n"))
    }

    // ── The account at the tap (Tron's review of #4125) ──

    private val accountA = PostingAccount.Lock(npub = "npubA", hex = "1".repeat(64))
    private val accountB = PostingAccount.Lock(npub = "npubB", hex = "2".repeat(64))
    private var active = accountA

    /** The signer as NostrService runs it: the active account signs, unless a lock says otherwise. */
    private fun accounts() {
        coEvery { nostr.queryRawEvents(any(), any(), any(), any(), any()) } returns emptyList()
        every { nostr.lockPostingAccount() } answers { active }
        every { nostr.requireStillPostingAs(any(), any()) } answers {
            if (firstArg<PostingAccount.Lock>() != active) throw PostingAccount.AccountChangedException()
        }
        coEvery { nostr.signEventAsync(any(), any(), any(), any(), any(), any(), any(), any(), any()) } coAnswers {
            val lock = arg<PostingAccount.Lock?>(5)
            if (lock != null && lock != active) throw PostingAccount.AccountChangedException()
            NostrEvent(id = "f".repeat(64), pubkey = active.hex, createdAt = 1, kind = 9734, tags = emptyList(), content = "", sig = "")
        }
    }

    private fun assertNothingPaidThenFreeAgain(result: Result<Unit>) = runBlocking {
        assertTrue(result.exceptionOrNull().toString(), result.exceptionOrNull()?.message.orEmpty().startsWith("The account changed"))
        coVerify(exactly = 0) { nwc.payInvoice(any(), any(), any(), any()) }
        assertFalse(service.pendingZaps.isPending(noteId))
        active = accountA
        assertTrue("back on the account, the same tap pays", service.zapNote(noteId, author, 21).isSuccess)
        coVerify(exactly = 1) { nwc.payInvoice(any(), any(), any(), any()) }
    }

    @Test fun `a paid zap goes in the log of the account that tapped, also after a switch`() = runBlocking {
        accounts()
        coEvery { nwc.payInvoice(any(), any(), any(), any()) } coAnswers { active = accountB; "preimage" }
        assertTrue(service.zapNote(noteId, author, 21).isSuccess)
        verify(exactly = 1) { sentZaps.paid(accountA.hex, invoice, 21) }
    }

    @Test fun `a switch during the address lookup never sends the zap as the other account`() = runBlocking {
        accounts()
        val address = LNURLService.resolveAddress("bob@example.com")
        var switchTo: PostingAccount.Lock? = accountB
        coEvery { LNURLService.resolveAddress(any()) } coAnswers { switchTo?.let { active = it; switchTo = null }; address }
        val result = service.zapNote(noteId, author, 21)
        coVerify(exactly = 0) { LNURLService.fetchInvoice(any(), any(), any(), any()) }
        assertNothingPaidThenFreeAgain(result)
    }

    @Test fun `a switch before a plain invoice is paid stops the zap`() = runBlocking {
        accounts()
        coEvery { LNURLService.resolveAddress(any()) } returns
            LNURLPayResponse(callback = "https://example.com/cb", maxSendable = 100_000_000_000, minSendable = 1_000, metadata = "[]", tag = "payRequest")
        var switchTo: PostingAccount.Lock? = accountB
        coEvery { LNURLService.fetchInvoice(any(), any(), any(), any()) } coAnswers { switchTo?.let { active = it; switchTo = null }; invoice }
        assertNothingPaidThenFreeAgain(service.zapNote(noteId, author, 21))
    }

    @Test fun `a switch after the zap was signed stops it before the wallet is asked`() = runBlocking {
        accounts()
        var switchTo: PostingAccount.Lock? = accountB
        coEvery { LNURLService.fetchInvoice(any(), any(), any(), any()) } coAnswers { switchTo?.let { active = it; switchTo = null }; invoice }
        assertNothingPaidThenFreeAgain(service.zapNote(noteId, author, 21))
    }
}
