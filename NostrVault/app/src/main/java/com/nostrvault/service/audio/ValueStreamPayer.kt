package com.nostrvault.service.audio

import com.nostrvault.service.LNURLPayResponse
import com.nostrvault.service.LNURLService
import com.nostrvault.service.NWCNotSentException
import com.nostrvault.service.NWCWalletException
import com.nostrvault.util.Bolt11

/**
 * Pays one streaming settle (F4 design §4c): lightning address → LNURL callback with the amount and a comment →
 * bolt11 → paid by the linked NWC wallet, refused when the invoice isn't for exactly the amount asked. No keysend. Apple twin `Services/Audio/ValueStreamPayer.swift`.
 */
object ValueStreamPayer {
    sealed interface Outcome {
        data class Paid(val feeSat: Long) : Outcome

        /** Nothing moved; it stays owed (fee too high, LNURL down, below the service's minimum, no wallet). */
        data class NotNow(val why: String) : Outcome

        /** The wallet may still pay: keep it in flight, never pay again. */
        data object MayStillSettle : Outcome
    }

    /** Pure: why the service's answer can't take [msat], or null. */
    fun amountProblem(pay: LNURLPayResponse, msat: Long): String? = when {
        msat < pay.minSendable -> "below the minimum"
        msat > pay.maxSendable -> "above the maximum"
        else -> null
    }

    /** Pure: the invoice must be for exactly the batch (LUD-06), or a service could take more than was asked. */
    fun invoiceMatches(bolt11: String, msat: Long): Boolean = Bolt11.msat(bolt11) == msat

    /**
     * [pay] pays a bolt11 through the linked NWC wallet; null when none is linked. NWC doesn't report the routing
     * fee here, so a paid settle counts no fee.
     */
    suspend fun settle(address: String, msat: Long, show: String, episode: String, pay: (suspend (String) -> Unit)?): Outcome {
        if (pay == null) return Outcome.NotNow("no wallet")
        val lnurl = try {
            LNURLService.resolveAddress(address)
        } catch (e: Exception) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            return Outcome.NotNow("lightning address didn't answer")
        }
        amountProblem(lnurl, msat)?.let { return Outcome.NotNow(it) }
        val comment = ValueStreamLedger.comment(show, episode, lnurl.commentAllowed)
        val bolt11 = try {
            LNURLService.fetchInvoice(callback = lnurl.callback, amountMsat = msat, zapRequest = null, comment = comment)
        } catch (e: Exception) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            return Outcome.NotNow("no invoice")
        }
        if (!invoiceMatches(bolt11, msat)) return Outcome.NotNow("their invoice didn't match")
        return try {
            pay(bolt11)
            Outcome.Paid(0)
        } catch (e: Exception) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            outcome(e)
        }
    }

    /** A wallet error: refused before paying stays owed; anything else may still settle and is never paid again. */
    fun outcome(e: Exception): Outcome = when {
        e is NWCNotSentException -> Outcome.NotNow("not paid")
        e is NWCWalletException && e.refusedBeforePaying -> Outcome.NotNow("not paid")
        else -> Outcome.MayStillSettle
    }
}
