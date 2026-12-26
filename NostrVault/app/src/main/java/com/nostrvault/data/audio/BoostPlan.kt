package com.nostrvault.data.audio

import com.nostrvault.service.audio.ValueStreamLedger
import com.nostrvault.util.TypedAmount
import com.nostrvault.util.ZapComment

/**
 * What a boost pays and says (F4 design §4e). Pure, so the sheet can show the split before anything is sent.
 * - The amount is split like streaming sats ([ValueStreamLedger.shares]): an app fee off the top, then the splits.
 *   Keysend-only recipients get nothing and the sheet says so.
 * - Each recipient whose LNURL takes zaps (`allowsNostr`) and whose Nostr key we know is **zapped**, with the message
 *   as the 9734 content. Everyone else gets an LNURL-pay with the comment `"Boost @12:34 · <episode>: <message>"`,
 *   cut to `commentAllowed`.
 * Apple twin `Models/Audio/BoostPlan.swift`.
 */
object BoostPlan {
    data class Payment(val recipient: ValueStreamLedger.Recipient, val sats: Long)

    val presets: List<Long> = listOf(100, 500, 1_000, 5_000)
    const val MAX_SATS: Long = 1_000_000

    /** The [preset], or what was [typed] instead: exactly that, or 0 (nothing to send) when it isn't an amount. */
    fun amount(typed: String, preset: Long): Long = if (typed.isBlank()) preset else TypedAmount.sats(typed, MAX_SATS) ?: 0

    /** Whole sats per payable recipient, in the order given. Rounds down; a share under 1 sat is not sent. */
    fun payments(sats: Long, recipients: List<ValueStreamLedger.Recipient>): List<Payment> {
        if (sats <= 0) return emptyList()
        val shares = ValueStreamLedger.shares(sats.toDouble() * 1000, recipients)
        val seen = HashSet<String>()
        return recipients.mapNotNull { r ->
            if (!seen.add(r.address)) return@mapNotNull null
            val whole = ((shares[r.address] ?: return@mapNotNull null) / 1000).toLong()
            if (whole >= 1) Payment(r, whole) else null
        }
    }

    fun total(payments: List<Payment>): Long = payments.sumOf { it.sats }

    /** Zap when the service takes zaps and we know who to name in `p`. */
    fun zaps(recipient: ValueStreamLedger.Recipient, allowsNostr: Boolean?): Boolean =
        allowsNostr == true && recipient.pubkey?.length == 64

    /** "12:34", or "1:02:03" past the hour. */
    fun timestamp(seconds: Double): String {
        val s = if (seconds.isFinite()) maxOf(0, seconds.toInt()) else 0
        val h = s / 3600
        val m = s / 60 % 60
        val sec = s % 60
        return if (h > 0) "%d:%02d:%02d".format(h, m, sec) else "%d:%02d".format(m, sec)
    }

    /** The LUD-12 comment, cut to what the service allows (null when it takes none). */
    fun comment(atSeconds: Double, episode: String, message: String, allowed: Int?): String? {
        if (allowed == null || allowed <= 0) return null
        val typed = ZapComment.content(message)
        var text = "Boost @${timestamp(atSeconds)} · $episode"
        if (typed.isNotEmpty()) text += ": $typed"
        return text.take(allowed)
    }

    /** The fee line under the split. */
    const val FEE_LINE = "Paid with your NWC wallet, which adds its own routing fee."

    /** Who gets nothing, for the line under the split. */
    fun skipped(recipients: List<ValueStreamLedger.Recipient>, payments: List<Payment>): List<ValueStreamLedger.Recipient> {
        val paid = payments.map { it.recipient.address }.toSet()
        return recipients.filter { !it.isFee && it.address !in paid }
    }
}
