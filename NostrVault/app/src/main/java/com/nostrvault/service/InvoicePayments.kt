package com.nostrvault.service

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.util.WalletTransaction
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import javax.inject.Inject
import javax.inject.Singleton

/** Where paying one invoice stands. */
sealed interface PayState {
    data object Idle : PayState
    data object Paying : PayState
    data object Paid : PayState

    /** The wallet was asked and hasn't said how it went: it may have paid. [looking] while its history is still being read. */
    data class Unclear(val looking: Boolean) : PayState

    /** Nothing was paid. */
    data class Failed(val message: String) : PayState

    /** Whether Pay may be offered: never while a payment is on its way or its result isn't known. */
    val mayPay: Boolean get() = this == Idle || this is Failed
}

/**
 * The payments started from invoice cards, one per invoice, for every card
 * that shows it. A payment runs here, not in the card, so it finishes after
 * the card has gone. Kept until the app closes.
 */
@Singleton
class InvoicePayments internal constructor(
    /** The wallet link to pay from, or null without one. */
    private val wallet: () -> String?,
    /** Returns once the wallet has proved it paid; throws otherwise. */
    private val payInvoice: suspend (invoice: String) -> Unit,
    /** The newest payments of the wallet behind this link. */
    private val history: suspend (wallet: String) -> List<WalletTransaction>,
    private val scope: CoroutineScope,
    private val waits: List<Long> = LOOK_AGAIN_MS,
) {
    @Inject constructor(nwcService: NWCService, walletStatus: WalletStatus, configStore: ConfigStore) : this(
        wallet = { configStore.config.value.nwcURI.takeIf { walletStatus.current().hasWallet } },
        payInvoice = { nwcService.payInvoice(it) },
        history = { nwcService.listTransactions(uri = it) },
        scope = CoroutineScope(SupervisorJob() + Dispatchers.Default),
    )

    private val _states = MutableStateFlow<Map<String, PayState>>(emptyMap())

    /** By invoice, as [com.nostrvault.util.NoteInvoices.Match.invoice] has it; one never paid isn't in it. */
    val states: StateFlow<Map<String, PayState>> = _states.asStateFlow()

    /** Pays [invoice], unless it is paid, being paid, or may have been. */
    fun pay(invoice: String) {
        if (!begin(invoice)) return
        scope.launch {
            val link = wallet()
            if (link == null) {
                set(invoice, PayState.Failed("Connect a wallet in the Wallet tab to pay invoices here."))
                return@launch
            }
            val result = try {
                payInvoice(invoice)
                PayState.Paid
            } catch (e: Exception) {
                if (nothingPaid(e)) PayState.Failed(e.message ?: "The payment failed.") else PayState.Unclear(looking = true)
            }
            set(invoice, result)
            if (result is PayState.Unclear) set(invoice, if (foundPaid(invoice, link)) PayState.Paid else PayState.Unclear(looking = false))
        }
    }

    @Synchronized private fun begin(invoice: String): Boolean {
        if (!(_states.value[invoice] ?: PayState.Idle).mayPay) return false
        set(invoice, PayState.Paying)
        return true
    }

    private fun set(invoice: String, state: PayState) = _states.update { it + (invoice to state) }

    /** Reads the wallet's history now and then until it lists [invoice] as paid. Not listed proves nothing. */
    private suspend fun foundPaid(invoice: String, link: String): Boolean {
        for (wait in waits) {
            delay(wait)
            try {
                if (history(link).any { it.pays(invoice) }) return true
            } catch (e: NWCWalletException) {
                if (e.isUnsupported) return false
            } catch (_: Exception) {
                // Not reachable now: the next look may be.
            }
        }
        return false
    }

    companion object {
        /** Soon at first, then every ten minutes for a day. */
        internal val LOOK_AGAIN_MS: List<Long> = listOf(5_000L, 15_000L, 30_000L, 60_000L, 120_000L, 300_000L) + List(144) { 600_000L }

        /** The wallet's error codes that prove nothing was paid: `NWCReply.refusedCodes` on iPhone and Mac. */
        internal val REFUSED = setOf(
            "PAYMENT_FAILED", "INSUFFICIENT_BALANCE", "QUOTA_EXCEEDED", "RATE_LIMITED",
            "RESTRICTED", "UNAUTHORIZED", "NOT_IMPLEMENTED", "UNSUPPORTED_ENCRYPTION",
        )

        /** Only what proves it; anything else, a missing or unknown code too, may still settle. */
        internal fun nothingPaid(e: Exception): Boolean =
            e is NWCNotSentException || (e is NWCWalletException && e.code.uppercase() in REFUSED)

        private fun WalletTransaction.pays(invoice: String): Boolean =
            direction == WalletTransaction.Direction.OUTGOING && state == WalletTransaction.State.SETTLED &&
                paymentHash != null && paymentHash == com.nostrvault.util.Bolt11.paymentHash(invoice)
    }
}
