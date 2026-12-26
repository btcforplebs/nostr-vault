package com.nostrvault.service.audio

import com.nostrvault.util.WalletTransaction
import kotlinx.serialization.Serializable
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone

/**
 * Streaming sats while listening (F4 design §4c-§4d). Pure, so tests pin the rules:
 * - accrue `rate × content-minutes` on the media clock (2× speed pays per minute of episode; pauses and skipped
 *   parts don't count);
 * - split by the episode's recipients, fee recipients off the top, keysend-only (`node`) recipients skipped and not
 *   moved to others (call 3);
 * - settle a recipient in batches: once it is owed max(min, 50 sats), or on a flush (episode end, 10 min paused,
 *   background) once it is owed its minimum; refuse a settle whose fee reserve is over 10%;
 * - hard caps per episode and per day, fees included;
 * - a settle the wallet never answered stays in flight until its history says how it ended, or a day has passed; one
 *   that may have been paid is never paid again;
 * - leftovers under a minimum stay owed 30 days, then are dropped.
 * Apple twin `Models/Audio/ValueStreamLedger.swift`.
 */
@Serializable
data class ValueStreamLedger(
    val owed: Map<String, Owed> = emptyMap(),
    /** Paid, fees included, per episode id and per UTC day ("2026-12-05"). */
    val paidPerEpisode: Map<String, Long> = emptyMap(),
    val paidPerDay: Map<String, Long> = emptyMap(),
    /**
     * Each person's sub-msat remainder, so short ticks add up. Kept apart: one shared remainder handed an unpayable
     * person's share, and most of a small share, to everyone else.
     */
    val carry: Map<String, Double> = emptyMap(),
    /** What is in flight, under the same keys as [owed]. */
    val sent: Map<String, Sent> = emptyMap(),
) {
    @Serializable
    data class Settings(
        val enabled: Boolean = false,
        val satsPerMinute: Int = 10,
        val capPerEpisode: Int = 500,
        val capPerDay: Int = 2_000,
    )

    /** One payee: a lightning address and its share. */
    @Serializable
    data class Recipient(
        val name: String? = null,
        val address: String,
        val split: Int,
        val isFee: Boolean = false,
        /** "lnaddress" pays; "node" (keysend) can't be paid from a melt. */
        val type: String = "lnaddress",
        /** The recipient's Nostr key, when known (a verified host, a song's author): a boost zaps it (§4e). */
        val pubkey: String? = null,
    ) {
        val payable: Boolean get() = type == "lnaddress" && address.contains("@")

        /** Named in a song's split, with no lightning address known: [address] is their pubkey. */
        val lacksAddress: Boolean get() = !payable && pubkey != null && address == pubkey
    }

    @Serializable
    data class Owed(
        val msat: Long = 0,
        val since: Long,
        /** A settle went to the mint and hasn't come back (wallet §4 risk 3). */
        val inFlightMsat: Long = 0,
    )

    /** A settle that is out, with what it takes to find out later how it ended (the app can stop before the answer). */
    @Serializable
    data class Sent(
        val episode: String,
        val day: String,
        /** Unix seconds. */
        val at: Long,
        /** The invoice's payment hash, saved just before the wallet is asked; null means no sats have moved. */
        val paymentHash: String? = null,
    )

    enum class Answer {
        PAID,

        /** The wallet was never asked, so nothing was paid and nothing will be: owed again. */
        NOT_PAID,

        /** Nobody can say how it ended. Cleared and not owed again, so it can't be paid twice. */
        OVER_UNKNOWN,

        /** Still out, or no answer yet. Stays in flight. */
        UNCLEAR,
    }

    data class Due(val address: String, val msat: Long)

    val owedTotal: Long get() = owed.values.sumOf { it.msat + it.inFlightMsat }

    /**
     * Adds [seconds] of content at the settings' rate, if streaming is on and neither cap is reached. Returns the new
     * ledger and false when a cap stopped it.
     */
    fun accrue(
        seconds: Double, settings: Settings, recipients: List<Recipient>,
        episode: String, day: String, now: Long, account: String = "",
    ): Pair<ValueStreamLedger, Boolean> {
        if (!settings.enabled || seconds <= 0) return this to true
        if (capped(settings, episode, day, account)) return this to false
        val msat = settings.satsPerMinute.toDouble() * 1000 * seconds / 60
        val parts = shares(msat, payees(recipients, account))
        val next = owed.toMutableMap()
        val rest = carry.toMutableMap()
        for ((address, m) in parts) {
            val share = m + (rest[address] ?: 0.0)
            val whole = share.toLong()
            rest[address] = share - whole
            if (whole <= 0) continue
            val o = next[address] ?: Owed(since = now)
            next[address] = o.copy(msat = o.msat + whole)
        }
        return copy(owed = next, carry = rest) to true
    }

    /** What another account owes doesn't count until it pays: it may never do so. */
    fun capped(settings: Settings, episode: String, day: String, account: String = ""): Boolean {
        val owes = owed.entries.sumOf { (key, o) ->
            o.inFlightMsat + if (parts(key).first == account.lowercase()) o.msat else 0L
        } / 1000
        return (paidPerEpisode[episode] ?: 0) + owes >= settings.capPerEpisode || (paidPerDay[day] ?: 0) + owes >= settings.capPerDay
    }

    /**
     * Gives what was owed before accounts were kept apart to [account], the one in use: it is the one that would have
     * paid it.
     */
    fun adopt(account: String): ValueStreamLedger {
        if (account.isEmpty() || owed.keys.none { parts(it).first.isEmpty() }) return this
        fun <V> Map<String, V>.kept() = mapKeys { (key, _) -> if (parts(key).first.isEmpty()) key(account, key) else key }
        // What is out moves along, or nobody could find out how it ended.
        return copy(owed = owed.kept(), sent = sent.kept())
    }

    /** Whole sats both limits still allow, with everything in flight counted as paid. */
    fun room(settings: Settings, episode: String, day: String): Long {
        val out = owed.values.sumOf { it.inFlightMsat } / 1000
        val left = minOf(settings.capPerDay - (paidPerDay[day] ?: 0), settings.capPerEpisode - (paidPerEpisode[episode] ?: 0))
        return maxOf(0, left - out)
    }

    /**
     * Recipients to pay now, with the msat to send (whole sats). [minSat] is each address's LNURL minimum in sats. Only
     * what [account] owes, under the keys it is kept by, and never more than [room] sats together: what another account
     * paid today counts too.
     */
    fun due(flush: Boolean, minSat: Map<String, Long>, account: String = "", room: Long = Long.MAX_VALUE): List<Due> {
        var left = room
        return owed.toSortedMap().mapNotNull { (address, o) ->
            if (o.inFlightMsat != 0L || parts(address).first != account.lowercase()) return@mapNotNull null
            val sats = minOf(o.msat / 1000, left)
            val min = maxOf(minSat[address] ?: 1, 1)
            val threshold = if (flush) min else maxOf(min, FLOOR_SATS)
            if (sats < threshold) return@mapNotNull null
            left -= sats
            Due(address, sats * 1000)
        }
    }

    fun markInFlight(address: String, msat: Long, out: Sent? = null): ValueStreamLedger {
        val o = owed[address] ?: return this
        if (o.msat < msat) return this
        return copy(
            owed = owed + (address to o.copy(msat = o.msat - msat, inFlightMsat = o.inFlightMsat + msat)),
            sent = if (out == null) sent else sent + (address to out),
        )
    }

    /** The wallet is about to be asked to pay the invoice with this payment hash. */
    fun paying(address: String, paymentHash: String): ValueStreamLedger {
        val out = sent[address] ?: return this
        return copy(sent = sent + (address to out.copy(paymentHash = paymentHash)))
    }

    /** Addresses with a settle out. */
    val inFlight: List<String> get() = owed.filter { it.value.inFlightMsat > 0 }.keys.sorted()

    /** How the settle ended: applies to everything in flight for [address]. */
    fun ended(address: String, answer: Answer, feeSat: Long = 0): ValueStreamLedger {
        val o = owed[address] ?: return this
        val msat = o.inFlightMsat
        val out = sent[address]
        return when {
            msat <= 0 || answer == Answer.UNCLEAR -> this
            answer == Answer.NOT_PAID -> failed(address, msat)
            // It may have been paid, so it counts toward the caps.
            out != null -> settled(address, msat, feeSat, out.episode, out.day)
            // From before settles were remembered: no telling which episode it was for.
            else -> copy(owed = if (o.msat == 0L) owed - address else owed + (address to o.copy(inFlightMsat = 0)))
        }
    }

    /** The settle came back paid: count it, fees included. */
    fun settled(address: String, msat: Long, feeSat: Long, episode: String, day: String): ValueStreamLedger {
        val o = owed[address] ?: return this
        val left = o.copy(inFlightMsat = maxOf(0, o.inFlightMsat - msat))
        val nextOwed = if (left.msat == 0L && left.inFlightMsat == 0L) owed - address else owed + (address to left)
        val sats = msat / 1000 + maxOf(feeSat, 0)
        return copy(
            owed = nextOwed,
            sent = sent - address,
            paidPerEpisode = paidPerEpisode + (episode to (paidPerEpisode[episode] ?: 0) + sats),
            paidPerDay = paidPerDay + (day to (paidPerDay[day] ?: 0) + sats),
        )
    }

    /** The settle failed before money moved: it is owed again. */
    fun failed(address: String, msat: Long): ValueStreamLedger {
        val o = owed[address] ?: return this
        val back = minOf(msat, o.inFlightMsat)
        return copy(
            owed = owed + (address to o.copy(inFlightMsat = o.inFlightMsat - back, msat = o.msat + back)),
            sent = sent - address,
        )
    }

    /** Drops what has been owed 30 days or more and is not in flight; also the dropped addresses. */
    fun dropOld(now: Long): Pair<ValueStreamLedger, List<String>> {
        val cutoff = now - LEFTOVER_DAYS * 86_400
        val old = owed.filter { it.value.since <= cutoff && it.value.inFlightMsat == 0L }.keys
        return copy(owed = owed - old) to old.sorted()
    }

    companion object {
        const val FLOOR_SATS = 50L
        const val MAX_FEE_SHARE = 0.10
        const val LEFTOVER_DAYS = 30L

        /** How long a settle with no answer waits for one. */
        const val UNANSWERED_SEC = 86_400L

        /**
         * How a settle that got no answer ended, from the wallet's history rows for its payment ([rows], empty when it
         * isn't there or the wallet didn't say). Only for one that isn't being sent right now.
         */
        fun answer(sent: Sent?, rows: List<WalletTransaction>, now: Long): Answer = when {
            sent == null -> Answer.OVER_UNKNOWN
            sent.paymentHash == null -> Answer.NOT_PAID
            rows.any { it.state == WalletTransaction.State.SETTLED } -> Answer.PAID
            // A "failed" row isn't final: the wallet can still turn it into a paid one, so it is never owed again.
            now - sent.at >= UNANSWERED_SEC -> Answer.OVER_UNKNOWN
            else -> Answer.UNCLEAR
        }

        /** What [owed] is kept under: the lightning address, and the account that listened. Only that account ever pays it. */
        fun key(account: String, address: String): String = if (account.isEmpty()) address else "${account.lowercase()}|$address"

        /** The account and the lightning address in a key. No account: from before they were kept apart. */
        fun parts(key: String): Pair<String, String> = key.substringBefore('|', "") to key.substringAfter('|')

        /** [recipients] as [account] pays them, for [accrue]. */
        private fun payees(recipients: List<Recipient>, account: String): List<Recipient> =
            recipients.map { it.copy(address = key(account, it.address)) }

        /**
         * Content seconds a tick may count: the media position moved forward by about what the wall clock and rate
         * allow. A seek (a jump) counts nothing; a pause counts nothing.
         */
        fun contentSeconds(from: Double, to: Double, wall: Double, rate: Double, playing: Boolean): Double {
            if (!playing || wall <= 0 || to <= from) return 0.0
            val moved = to - from
            val expected = wall * maxOf(rate, 0.1)
            return if (moved <= expected * 1.5 + 1) moved else 0.0
        }

        /**
         * Each payable recipient's share of [msat]: fee recipients take their percent off the top, the rest is split
         * by `split`. Unpayable shares are dropped, not moved (call 3).
         */
        fun shares(msat: Double, recipients: List<Recipient>): Map<String, Double> {
            val out = LinkedHashMap<String, Double>()
            var rest = msat
            for (r in recipients.filter { it.isFee }) {
                val cut = msat * r.split.coerceIn(0, 100) / 100
                rest -= cut
                if (r.payable) out[r.address] = (out[r.address] ?: 0.0) + cut
            }
            val normal = recipients.filter { !it.isFee }
            val total = normal.sumOf { maxOf(it.split, 0).toLong() }
            if (total <= 0 || rest <= 0) return out
            for (r in normal.filter { it.payable }) {
                out[r.address] = (out[r.address] ?: 0.0) + rest * maxOf(r.split, 0) / total
            }
            return out
        }

        /** True when the mint's fee reserve is too big a share of a settle. */
        fun feeTooHigh(amountSat: Long, feeReserveSat: Long): Boolean =
            feeReserveSat.toDouble() > amountSat.toDouble() * MAX_FEE_SHARE

        fun day(time: Long): String = SimpleDateFormat("yyyy-MM-dd", Locale.US)
            .apply { timeZone = TimeZone.getTimeZone("UTC") }
            .format(Date(time * 1000))

        /** The comment a settle carries, cut to the service's limit. */
        fun comment(show: String, episode: String, allowed: Int?): String? {
            if (allowed == null || allowed <= 0) return null
            return "Stream · $show · $episode · via Nostr Vault".take(allowed)
        }
    }
}
