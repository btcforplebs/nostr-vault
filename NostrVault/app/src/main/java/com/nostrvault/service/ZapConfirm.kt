package com.nostrvault.service

import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.put

/**
 * A zap the wallet hasn't confirmed is not a failed zap
 * (RESEARCH/NV_MINIBITS_ZAP_REVIEW_2026_11_19.md, Logen 4f097fe0). A phone
 * wallet or a slow route can take well over a minute, so:
 *
 * - the wallet gets [WALLET_WAIT_MS] to answer `pay_invoice` (was 15 s);
 * - the zap's own receipt (kind 9735 for the exact invoice we paid) counts as
 *   paid, whether it shows up before the wallet answers or after;
 * - no answer is "may still arrive", never "failed", and a receipt arriving in
 *   the next [RECEIPT_WATCH_MS] still lights the bolt;
 * - zapping the same note again while one is pending asks first ([PendingZaps]).
 *
 * Same names and timings as the iPhone/Mac twin.
 */
object ZapConfirm {
    /** How long the wallet gets to answer pay_invoice. */
    const val WALLET_WAIT_MS = 90_000L
    /** After that, how long a receipt still lights the bolt. */
    const val RECEIPT_WATCH_MS = 120_000L
    /**
     * How long a receipt is looked for when the wallet answered with an error that may still
     * settle (Zeus's "Rate limit exceeded"): a wallet that said no rarely pays later, so the
     * app gives up sooner and says so. Apple twin: same rule (Tidy, 2026-12-31).
     */
    const val ERROR_RECEIPT_WATCH_MS = 60_000L
    /** How often the receipt relays are asked. */
    const val RECEIPT_POLL_MS = 10_000L
    /** How long one ask of the receipt relays may take. */
    const val RECEIPT_QUERY_MS = 6_000L

    /**
     * The kind-9735 filter for a zap's receipt: to [recipient], for [noteId]
     * when there is one, since a little before the zap request was signed.
     */
    fun receiptFilter(recipient: String, noteId: String, sinceSeconds: Long): String = buildJsonObject {
        put("kinds", buildJsonArray { add(JsonPrimitive(9735)) })
        put("#p", buildJsonArray { add(JsonPrimitive(recipient)) })
        if (noteId.isNotEmpty()) put("#e", buildJsonArray { add(JsonPrimitive(noteId)) })
        put("since", sinceSeconds - 60)
        put("limit", 50)
    }.toString()

    /**
     * True when [event] is a zap receipt for exactly [invoice]: its `bolt11`
     * tag is the invoice we paid. The receipt is signed by the provider that
     * issued that invoice, so it proves this payment, not some other zap.
     */
    fun receiptPaysInvoice(event: JsonObject, invoice: String): Boolean {
        if ((event["kind"] as? JsonPrimitive)?.intOrNull != 9735) return false
        val tags = event["tags"] as? JsonArray ?: return false
        return tags.any { tag ->
            val t = tag as? JsonArray ?: return@any false
            t.size >= 2 &&
                (t[0] as? JsonPrimitive)?.content == "bolt11" &&
                (t[1] as? JsonPrimitive)?.content.equals(invoice, ignoreCase = true)
        }
    }
}

/**
 * Zaps waiting on their wallet or receipt, by note (or `p:<pubkey>` for a
 * profile zap). A new zap on a pending note is held once with a question; the
 * same zap tapped again within [CONFIRM_MS] goes through.
 */
class PendingZaps(private val now: () -> Long = { System.currentTimeMillis() }) {
    /** Every zap still open on a key, each on its own: one ending says nothing about another. */
    private val open = HashMap<String, MutableSet<Claim>>()
    private val asked = HashMap<String, Long>()

    private fun live(key: String): Boolean {
        val claims = open[key] ?: return false
        claims.removeAll { c -> c.answeredAt?.let { now() - it > PENDING_MS } == true }
        if (claims.isEmpty()) open.remove(key)
        return claims.isNotEmpty()
    }

    /** True when the zap should go ahead; false means "ask first" (the caller says so and stops). */
    private fun mayZap(key: String): Boolean {
        if (!live(key)) return true
        val t = now()
        if (asked[key]?.let { t - it <= CONFIRM_MS } == true) return true
        asked[key] = t
        return false
    }

    /**
     * Takes [key] for one zap from the first tap, before any lookup, signing or invoice, so a second
     * tap meanwhile is asked first. Null means "ask first". The caller calls [Claim.answered] once
     * the wallet was asked, then [Claim.end] when this zap is settled, or [Claim.release] either way.
     */
    @Synchronized
    fun claim(key: String): Claim? {
        if (!mayZap(key)) return null
        // An answer given to an earlier zap's question doesn't count for this one.
        asked.remove(key)
        return Claim(key).also { open.getOrPut(key) { mutableSetOf() }.add(it) }
    }

    /** One zap's hold on its key. It never touches another zap's. */
    inner class Claim internal constructor(private val key: String) {
        /**
         * When the wallet answered or gave up; the pending window runs from here. Null while it
         * hasn't: the zap stays pending however long that takes, as a slow NWC wallet can outlast
         * [PENDING_MS].
         */
        internal var answeredAt: Long? = null
            private set

        fun answered() = synchronized(this@PendingZaps) { answeredAt = now() }

        /** The wallet was never asked: this zap no longer counts. Does nothing once [answered]. */
        fun release() = synchronized(this@PendingZaps) { if (answeredAt == null) end() }

        /** Paid, refused or given up on: this zap no longer counts. */
        fun end(): Unit = synchronized(this@PendingZaps) {
            val claims = open[key] ?: return
            claims.remove(this)
            if (claims.isEmpty()) open.remove(key)
        }
    }

    @Synchronized
    fun isPending(key: String): Boolean = live(key)

    companion object {
        /** A zap counts as pending for the wallet wait plus the receipt watch. */
        const val PENDING_MS = ZapConfirm.WALLET_WAIT_MS + ZapConfirm.RECEIPT_WATCH_MS
        /** A second tap within this long after the question sends another zap. */
        const val CONFIRM_MS = 15_000L

        fun key(noteId: String, recipient: String): String = noteId.ifEmpty { "p:$recipient" }
    }
}
