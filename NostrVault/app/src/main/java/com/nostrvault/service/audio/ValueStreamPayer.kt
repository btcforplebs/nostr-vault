package com.nostrvault.service.audio

import com.nostrvault.service.LNURLPayResponse
import com.nostrvault.service.LNURLService
import com.nostrvault.service.cashu.CashuException
import com.nostrvault.service.cashu.CashuWalletService
import com.nostrvault.util.Bolt11

/**
 * Pays one streaming settle (F4 design §4c): lightning address → LNURL callback with the amount and a comment →
 * bolt11 → a melt from the built-in Cashu wallet, refused when the invoice isn't for exactly the amount asked or the
 * mint's fee reserve is over 10%. No keysend. Apple twin `Services/Audio/ValueStreamPayer.swift`.
 */
object ValueStreamPayer {
    sealed interface Outcome {
        data class Paid(val feeSat: Long) : Outcome

        /** Nothing moved; it stays owed (fee too high, LNURL down, below the service's minimum, no wallet). */
        data class NotNow(val why: String) : Outcome

        /** The mint may still pay: keep it in flight, never pay again. */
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

    /** Pure: the mint's fee for a paid settle. */
    fun feeOf(spent: Long, change: Long, amountSat: Long): Long = maxOf(0, spent - change - amountSat)

    suspend fun settle(address: String, msat: Long, show: String, episode: String, wallet: () -> CashuWalletService): Outcome {
        val pay = try {
            LNURLService.resolveAddress(address)
        } catch (e: Exception) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            return Outcome.NotNow("lightning address didn't answer")
        }
        amountProblem(pay, msat)?.let { return Outcome.NotNow(it) }
        val comment = ValueStreamLedger.comment(show, episode, pay.commentAllowed)
        val bolt11 = try {
            LNURLService.fetchInvoice(callback = pay.callback, amountMsat = msat, zapRequest = null, comment = comment)
        } catch (e: Exception) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            return Outcome.NotNow("no invoice")
        }
        if (!invoiceMatches(bolt11, msat)) return Outcome.NotNow("their invoice didn't match")
        val w = try {
            wallet()
        } catch (e: CashuException) {
            return Outcome.NotNow("no built-in wallet")
        }
        return try {
            val result = w.payInvoice(bolt11, maxFeeShare = ValueStreamLedger.MAX_FEE_SHARE)
            Outcome.Paid(feeOf(result.spent, result.change, msat / 1000))
        } catch (e: CashuException) {
            when {
                e.mayStillSettle -> Outcome.MayStillSettle
                e.code == CashuWalletService.FEE_TOO_HIGH -> Outcome.NotNow("fee too high")
                e.refusedBeforePaying -> Outcome.NotNow("not paid")
                // Anything after the mint call: the engine's journal finishes it; never pay it again.
                else -> Outcome.MayStillSettle
            }
        } catch (e: Exception) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            Outcome.MayStillSettle
        }
    }
}
