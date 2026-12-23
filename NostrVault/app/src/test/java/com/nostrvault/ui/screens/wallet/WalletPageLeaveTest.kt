package com.nostrvault.ui.screens.wallet

import androidx.lifecycle.viewModelScope
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.relay.HavenConfig
import com.nostrvault.service.LNURLPayResponse
import com.nostrvault.service.LNURLService
import com.nostrvault.service.NWCNoPreimageException
import com.nostrvault.service.NWCService
import com.nostrvault.service.NWCTimeoutException
import com.nostrvault.service.NWCWalletException
import com.nostrvault.service.WalletPayments
import com.nostrvault.service.WalletState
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
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/** Back on the wallet page mid-payment: the result still comes, and paying again warns first (AN1 bug 8). */
@OptIn(ExperimentalCoroutinesApi::class)
class WalletPageLeaveTest {
    private val invoice = "lnbc210n1pjunk"
    private val nwc = mockk<NWCService>(relaxed = true)
    private val pills = mockk<NotificationManager>(relaxed = true)
    private lateinit var payments: WalletPayments

    @Before fun setUp() {
        Dispatchers.setMain(UnconfinedTestDispatcher())
        payments = WalletPayments(nwc, pills, FakePrefs(), CoroutineScope(SupervisorJob() + Dispatchers.Unconfined))
    }

    @After fun tearDown() = Dispatchers.resetMain()

    private fun page() = WalletViewModel(
        configStore = mockk<ConfigStore>(relaxed = true) { every { config } returns MutableStateFlow(HavenConfig()) },
        nwcService = nwc,
        nostrService = mockk(relaxed = true),
        zapHistoryService = mockk(relaxed = true),
        nwcBackupService = mockk(relaxed = true),
        walletStatus = mockk<WalletStatus>(relaxed = true) { every { state } returns MutableStateFlow(WalletState()) },
        payments = payments,
    )

    @Test fun `the result comes after the page is gone, and a retry on a new page needs the warning`() {
        val wallet = CompletableDeferred<String>()
        coEvery { nwc.payInvoice(any(), any(), any()) } coAnswers { wallet.await() }
        page().let { it.payInvoice(invoice, warned = false); it.viewModelScope.cancel() }

        val again = page()
        assertTrue("still paying", again.busy.value)
        again.payInvoice(invoice, warned = false)
        coVerify(exactly = 1) { nwc.payInvoice(any(), any(), any()) }

        wallet.completeExceptionally(NWCTimeoutException())
        verify(exactly = 1) { pills.showError(WalletPayments.MAY_STILL_PAY, any(), any()) }
        assertFalse(again.busy.value)
        assertNotNull("the dialog warns", again.unclearPayment.value)
        again.payInvoice(invoice, warned = false)
        coVerify(exactly = 1) { nwc.payInvoice(any(), any(), any()) }
        again.payInvoice(invoice, warned = true)
        coVerify(exactly = 2) { nwc.payInvoice(any(), any(), any()) }
    }

    /** Send must not be one tap away after an answer that may still pay; a refusal keeps what was typed. */
    @Test fun `the send form clears when the payment may have gone and stays when it was refused`() {
        mockkObject(LNURLService)
        try {
            coEvery { LNURLService.fetchInvoice(any(), any(), any(), any()) } returns invoice
            val address = LNURLPayResponse(
                callback = "https://example.com/cb", maxSendable = 100_000_000, minSendable = 1_000, metadata = "[]", tag = "payRequest",
            )
            var cleared = 0
            fun send(warned: Boolean = false, msat: Long = 21_000) =
                page().payLnurl(address, msat, "bob@example.com", "", warned) { cleared++ }

            coEvery { nwc.payInvoice(any(), any(), any()) } throws NWCWalletException("INSUFFICIENT_BALANCE", "low")
            send()
            assertEquals("refused", 0, cleared)
            send(msat = 22_000)
            assertEquals("an invoice for another amount is never paid", 0, cleared)
            coVerify(exactly = 1) { nwc.payInvoice(any(), any(), any()) }

            coEvery { nwc.payInvoice(any(), any(), any()) } throws NWCNoPreimageException()
            send()
            assertEquals("may still pay", 1, cleared)
            assertEquals("21 sats to bob@example.com", payments.unclear.value?.what)
        } finally {
            unmockkObject(LNURLService)
        }
    }
}
