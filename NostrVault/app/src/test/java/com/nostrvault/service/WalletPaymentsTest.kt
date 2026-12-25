package com.nostrvault.service

import com.nostrvault.service.groups.FakePrefs
import com.nostrvault.ui.notification.NotificationManager
import com.nostrvault.util.Bolt11
import com.nostrvault.util.WalletTransaction
import io.mockk.coEvery
import io.mockk.coVerify
import io.mockk.mockk
import io.mockk.verify
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** A wallet payment outlives its page, and an unconfirmed one is warned about before the next (AN1 bug 8). */
class WalletPaymentsTest {
    private val invoice = "lnbc210n1pjunk"
    private val nwc = mockk<NWCService>(relaxed = true)
    private val pills = mockk<NotificationManager>(relaxed = true)
    private val prefs = FakePrefs()
    private var clock = 1_000L

    private fun payments() =
        WalletPayments(nwc, pills, prefs, CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)) { clock }

    private fun WalletPayments.send(warned: Boolean = false) = pay("21 sats to bob", "Sent.", warned) { invoice }

    private suspend fun leaveUnclear(p: WalletPayments) {
        coEvery { nwc.payInvoice(any(), any(), any()) } throws NWCTimeoutException()
        assertEquals(WalletPayments.Outcome.MayStillPay, p.send()!!.await())
    }

    @Test fun `leaving the page neither stops the payment nor loses its result`() = runBlocking {
        val wallet = CompletableDeferred<String>()
        coEvery { nwc.payInvoice(any(), any(), any()) } coAnswers { wallet.await() }
        val p = payments()
        val page = launch(Dispatchers.Unconfined) { p.send()!!.await() }
        page.cancelAndJoin() // Back
        assertTrue("a page opened now still says Paying", p.paying.value)
        assertNull("and can't start another", p.send(warned = true))
        wallet.complete("preimage")
        verify(exactly = 1) { pills.showToast("Sent.", any()) }
        assertFalse(p.paying.value)
        assertTrue(p.unclear.value.isEmpty())
    }

    @Test fun `an unconfirmed payment is warned about before another goes out`() = runBlocking {
        val p = payments()
        leaveUnclear(p)
        verify { pills.showError(WalletPayments.MAY_STILL_PAY, any(), any()) }
        assertNull("no warning, no payment", p.send())
        coVerify(exactly = 1) { nwc.payInvoice(any(), any(), any()) }
        coEvery { nwc.payInvoice(any(), any(), any()) } returns "preimage"
        assertEquals(WalletPayments.Outcome.Paid, p.send(warned = true)!!.await())
    }

    @Test fun `the warning outlives the app being closed while the wallet is asked`() {
        coEvery { nwc.payInvoice(any(), any(), any()) } coAnswers { CompletableDeferred<String>().await() }
        payments().send()
        val next = payments() // the app starts again
        assertEquals("21 sats to bob", next.unclear.value.single().what)
        assertNull(next.send())
        clock += WalletPayments.KEEP_MS + 1
        assertTrue(payments().unclear.value.isEmpty())
    }

    @Test fun `a refused payment can be tried again without a warning`() = runBlocking {
        val p = payments()
        coEvery { nwc.payInvoice(any(), any(), any()) } throws NWCWalletException("INSUFFICIENT_BALANCE", "Not enough")
        assertEquals(WalletPayments.Outcome.NotPaid("Not enough"), p.send()!!.await())
        assertTrue(p.unclear.value.isEmpty())
        assertNotNull(p.send())
    }

    @Test fun `a payment that never went leaves an earlier unclear one warned about`() = runBlocking {
        val p = payments()
        leaveUnclear(p)
        coEvery { nwc.payInvoice(any(), any(), any()) } throws NWCNotSentException("No relay")
        p.send(warned = true)!!.await()
        assertEquals(1, p.unclear.value.size)
        p.pay("9 sats", "Sent.", warned = true) { throw java.io.IOException("no invoice") }!!.await()
        assertEquals("21 sats to bob", p.unclear.value.single().what)
    }

    @Test fun `history showing how it ended clears the warning`() {
        val hash = "ab".repeat(32)
        prefs.map["unclear"] = """[{"what":"21 sats","atMs":1000,"paymentHash":"$hash"}]"""
        val p = payments()
        fun tx(h: String, state: WalletTransaction.State) = WalletTransaction(
            id = h, direction = WalletTransaction.Direction.OUTGOING, state = state, amountSats = 21, feeSats = 0,
            description = null, createdAt = 1, settledAt = null, paymentHash = h,
        )
        p.seenInHistory(listOf(tx("cd".repeat(32), WalletTransaction.State.SETTLED), tx(hash, WalletTransaction.State.PENDING)))
        assertEquals(1, p.unclear.value.size)
        p.seenInHistory(listOf(tx(hash, WalletTransaction.State.SETTLED)))
        assertTrue(p.unclear.value.isEmpty())
    }

    // ── Several at once (Tron's review of #4125) ──

    /** Two readable invoices with different payment hashes. */
    private val a = invoiceFor('p')
    private val b = invoiceFor('z')

    private fun invoiceFor(c: Char) = "lnbc210n1" + "q".repeat(7) + "pp5" + c.toString().repeat(52) + "q".repeat(110)

    private fun WalletPayments.send(what: String, bolt11: String) = runBlocking { pay(what, "Sent.", warned = true) { bolt11 }!!.await() }

    private fun WalletPayments.open() = current().map { it.what }

    private fun walletIsSilent() = coEvery { nwc.payInvoice(any(), any(), any()) } throws NWCTimeoutException()

    private fun walletPays() = coEvery { nwc.payInvoice(any(), any(), any()) } returns "preimage"

    private fun outgoing(bolt11: String, state: WalletTransaction.State) = Bolt11.paymentHash(bolt11)!!.let {
        WalletTransaction(
            id = it, direction = WalletTransaction.Direction.OUTGOING, state = state, amountSats = 21, feeSats = 0,
            description = null, createdAt = 1, settledAt = null, paymentHash = it.uppercase(),
        )
    }

    private fun assertWarnsBeforeRetry(p: WalletPayments) {
        assertNull(p.pay("A", "Sent.", warned = false) { a })
        verify { pills.showError(match { "(A)" in it }, any(), any()) }
    }

    @Test fun `a second payment that is paid leaves the first unclear one warned about`() {
        val p = payments()
        walletIsSilent()
        p.send("A", a)
        walletPays()
        assertEquals(WalletPayments.Outcome.Paid, p.send("B", b))
        assertEquals(listOf("A"), p.open())
        assertWarnsBeforeRetry(p)
    }

    @Test fun `two unclear payments are both warned about, and history ends only the one it shows`() {
        val p = payments()
        walletIsSilent()
        p.send("A", a)
        p.send("B", b)
        assertEquals(listOf("A", "B"), p.open())
        assertTrue("A; B" in WalletPayments.warning(p.current()))
        p.seenInHistory(listOf(outgoing(b, WalletTransaction.State.SETTLED), outgoing(a, WalletTransaction.State.PENDING)))
        assertEquals(listOf("A"), p.open())
        assertWarnsBeforeRetry(p)
        p.seenInHistory(listOf(outgoing(a, WalletTransaction.State.SETTLED)))
        assertNotNull("both ended, no warning", p.pay("C", "Sent.", warned = false) { b })
    }

    @Test fun `two unclear payments outlive a restart, each for its own 24 hours`() {
        walletIsSilent()
        payments().send("A", a)
        clock += 1_000
        payments().send("B", b)
        val next = payments()
        assertEquals(listOf("A", "B"), next.open())
        next.seenInHistory(listOf(outgoing(a, WalletTransaction.State.SETTLED)))
        assertEquals(listOf("B"), payments().open())
    }

    @Test fun `an app left open stops warning about each payment after 24 hours`() {
        val p = payments()
        walletIsSilent()
        p.send("A", a)
        clock += 1_000
        p.send("B", b)
        clock = 1_000 + WalletPayments.KEEP_MS + 1
        assertEquals(listOf("B"), p.open())
        clock += 1_000
        assertEquals(emptyList<String>(), p.open())
        assertNotNull(p.pay("A", "Sent.", warned = false) { a })
    }

    @Test fun `paying the same invoice again settles its earlier try, a refusal doesn't`() {
        val p = payments()
        walletIsSilent()
        p.send("A", a)
        coEvery { nwc.payInvoice(any(), any(), any()) } throws NWCWalletException("INSUFFICIENT_BALANCE", "Not enough")
        p.send("A again", a)
        assertEquals(listOf("A"), p.open())
        walletPays()
        p.send("A again", a)
        assertEquals(emptyList<String>(), p.open())
    }

    @Test fun `invoices this app can't read are remembered apart`() {
        val p = payments()
        walletIsSilent()
        p.send("A", invoice)
        walletPays()
        p.send("B", invoice)
        assertEquals("no hash to match by, so A stays", listOf("A"), p.open())
    }
}
