package com.nostrvault.service

import com.nostrvault.service.groups.FakePrefs
import com.nostrvault.ui.notification.NotificationManager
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
        assertNull(p.unclear.value)
    }

    @Test fun `an unconfirmed payment is warned about before another goes out`() = runBlocking {
        val p = payments()
        leaveUnclear(p)
        verify { pills.showError(WalletPayments.MAY_STILL_PAY, any(), any()) }
        assertNull("no warning, no payment", p.send())
        coVerify(exactly = 1) { nwc.payInvoice(any(), any(), any()) }
        coEvery { nwc.payInvoice(any(), any(), any()) } returns "preimage"
        assertEquals(WalletPayments.Outcome.Paid, p.send(warned = true)!!.await())
        assertNull(p.unclear.value)
    }

    @Test fun `the warning outlives the app being closed while the wallet is asked`() {
        coEvery { nwc.payInvoice(any(), any(), any()) } coAnswers { CompletableDeferred<String>().await() }
        payments().send()
        val next = payments() // the app starts again
        assertEquals("21 sats to bob", next.unclear.value?.what)
        assertNull(next.send())
        clock += WalletPayments.KEEP_MS + 1
        assertNull(payments().unclear.value)
    }

    @Test fun `a refused payment can be tried again without a warning`() = runBlocking {
        val p = payments()
        coEvery { nwc.payInvoice(any(), any(), any()) } throws NWCWalletException("INSUFFICIENT_BALANCE", "Not enough")
        assertEquals(WalletPayments.Outcome.NotPaid("Not enough"), p.send()!!.await())
        assertNull(p.unclear.value)
        assertNotNull(p.send())
    }

    @Test fun `a payment that never went leaves an earlier unclear one warned about`() = runBlocking {
        val p = payments()
        leaveUnclear(p)
        coEvery { nwc.payInvoice(any(), any(), any()) } throws NWCNotSentException("No relay")
        p.send(warned = true)!!.await()
        assertNotNull(p.unclear.value)
        p.pay("9 sats", "Sent.", warned = true) { throw java.io.IOException("no invoice") }!!.await()
        assertEquals("21 sats to bob", p.unclear.value?.what)
    }

    @Test fun `history showing how it ended clears the warning`() {
        val hash = "ab".repeat(32)
        prefs.map["unclear"] = """{"what":"21 sats","atMs":1000,"paymentHash":"$hash"}"""
        val p = payments()
        fun tx(h: String, state: WalletTransaction.State) = WalletTransaction(
            id = h, direction = WalletTransaction.Direction.OUTGOING, state = state, amountSats = 21, feeSats = 0,
            description = null, createdAt = 1, settledAt = null, paymentHash = h,
        )
        p.seenInHistory(listOf(tx("cd".repeat(32), WalletTransaction.State.SETTLED), tx(hash, WalletTransaction.State.PENDING)))
        assertNotNull(p.unclear.value)
        p.seenInHistory(listOf(tx(hash, WalletTransaction.State.SETTLED)))
        assertNull(p.unclear.value)
    }
}
