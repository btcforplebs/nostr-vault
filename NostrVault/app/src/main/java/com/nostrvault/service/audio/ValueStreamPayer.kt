package com.nostrvault.service.audio

import com.nostrvault.service.LNURLPayResponse
import com.nostrvault.service.LNURLService
import com.nostrvault.service.NWCNotSentException
import com.nostrvault.service.NWCWalletException
import com.nostrvault.util.Bolt11
import com.nostrvault.util.WalletTransaction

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
     * fee here, so a paid settle counts no fee. [willPay] gets the payment hash just before that and saves it, so a
     * stopped app can still ask how it ended; false (not saved) means it isn't paid now.
     */
    suspend fun settle(
        address: String, msat: Long, show: String, episode: String,
        willPay: suspend (paymentHash: String) -> Boolean, pay: (suspend (String) -> Unit)?,
    ): Outcome {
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
        // Without its hash, no answer could ever be matched to it.
        val hash = Bolt11.paymentHash(bolt11) ?: return Outcome.NotNow("their invoice can't be read")
        if (!willPay(hash)) return Outcome.NotNow("couldn't save it first")
        return try {
            pay(bolt11)
            Outcome.Paid(0)
        } catch (e: Exception) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            outcome(e)
        }
    }

    /**
     * The wallet's history rows for payments that got no answer, by payment hash: newest first, a page at a time
     * ([page] takes an offset), back to [since] (unix seconds). Empty when the wallet doesn't share its history.
     */
    suspend fun inHistory(
        hashes: Set<String>, since: Long, page: suspend (offset: Int) -> List<WalletTransaction>,
    ): Map<String, List<WalletTransaction>> {
        if (hashes.isEmpty()) return emptyMap()
        val rows = mutableListOf<WalletTransaction>()
        try {
            for (i in 0 until HISTORY_PAGES) {
                val got = page(rows.size)
                rows += got
                // An hour's slack: the wallet's clock isn't this phone's.
                if (got.isEmpty() || got.minOf { it.createdAt } < since - 3_600) break
            }
        } catch (e: Exception) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            return emptyMap()
        }
        return rows.filter { it.direction == WalletTransaction.Direction.OUTGOING }
            .mapNotNull { row -> row.paymentHash?.lowercase()?.takeIf { it in hashes }?.let { it to row } }
            .groupBy({ it.first }, { it.second })
    }

    private const val HISTORY_PAGES = 5

    /** A wallet error: refused before paying stays owed; anything else may still settle and is never paid again. */
    fun outcome(e: Exception): Outcome = when {
        e is NWCNotSentException -> Outcome.NotNow("not paid")
        e is NWCWalletException && e.refusedBeforePaying -> Outcome.NotNow("not paid")
        else -> Outcome.MayStillSettle
    }
}
