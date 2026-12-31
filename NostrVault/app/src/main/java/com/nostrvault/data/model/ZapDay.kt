package com.nostrvault.data.model

import com.nostrvault.util.Bolt11
import com.nostrvault.util.WalletTransaction
import com.nostrvault.util.ZapDetail
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject

/**
 * The dashboard's zaps of the last 24 hours: to you, and sent by you. A side
 * is null when nothing could be asked, which is not the same as 0. Pure, so
 * the counting rules are unit-tested. Twin: ZapDay on iPhone and Mac.
 */
data class ZapDay(val toYou: List<Zap>? = null, val sent: List<Zap>? = null) {
    val satsToYou: Long? get() = toYou?.sumOf { it.sats }
    val satsSent: Long? get() = sent?.sumOf { it.sats }

    data class Zap(
        /** The payment hash, so one payment is one zap wherever it was seen. */
        val key: String,
        val sats: Long,
        /** Unix seconds. */
        val at: Long,
        /** Who zapped you, or who you zapped. Null for an anonymous zap, or one only this phone's log knows. */
        val person: String? = null,
        val comment: String? = null,
        val postId: String? = null,
        val origin: Origin = Origin.RECEIPT,
    )

    enum class Origin {
        RECEIPT, ANONYMOUS, BLOCKED,
        /** Only the log of zaps sent here knows it: no receipt, so no name. */
        LOG,
    }

    /** What someone you blocked wrote isn't shown; their sats were still paid, so they count. */
    fun hiding(blocked: Set<String>): ZapDay {
        fun List<Zap>.hidden() = map { z ->
            if (z.person != null && z.person in blocked) z.copy(person = null, comment = null, origin = Origin.BLOCKED) else z
        }
        return ZapDay(toYou?.hidden(), sent?.hidden())
    }

    /** A zap this app sent, from its own log ([com.nostrvault.service.SentZapLog]). */
    data class Logged(val hash: String, val sats: Long, val at: Long)

    /** A receipt whose request holds up. Whether its publisher may speak for [recipient] is still to be asked. */
    data class Receipt(
        val publisher: String,
        val recipient: String,
        val key: String,
        val sats: Long,
        val at: Long,
        val request: ZapDetail,
    ) {
        companion object {
            /**
             * [event] when it is a receipt for a signed zap request that says the same as the receipt: same person
             * paid, same sender, same amount. The receipt's own signature is checked by whoever fetched it. Same
             * checks as the web app's `zapRequest` (notifications.js).
             */
            fun of(event: DashboardEvent, verify: (String) -> Boolean): Receipt? {
                if (event.kind != FeedDashboardSnapshot.ZAP_RECEIPT_KIND) return null
                fun tag(name: String) = event.tags.firstOrNull { it.size >= 2 && it[0] == name }?.get(1)
                val recipient = tag("p") ?: return null
                val invoice = tag("bolt11")?.trim()?.lowercase() ?: return null
                val sats = Bolt11.satsOrNull(invoice) ?: return null
                val request = signedRequest(tag("description") ?: return null, sats, verify) ?: return null
                if (request.recipientPubkey != recipient) return null
                tag("P")?.let { if (it != request.senderPubkey) return null }
                return Receipt(event.pubkey, recipient, Bolt11.paymentHash(invoice) ?: invoice, sats, event.createdAt, request)
            }
        }
    }

    companion object {
        private val json = Json { ignoreUnknownKeys = true }

        /** The zap request in [text], if its author signed it and it asks for [sats] (or names no amount). */
        private fun signedRequest(text: String, sats: Long, verify: (String) -> Boolean): ZapDetail? {
            val request = ZapDetail.fromZapRequest(text) ?: return null
            val tags = runCatching { ZapDetail.parseTags((json.parseToJsonElement(text) as JsonObject)["tags"]) }.getOrNull() ?: return null
            tags.firstOrNull { it.size >= 2 && it[0] == "amount" }?.let { if (it[1].toLongOrNull()?.div(1000) != sats) return null }
            return request.takeIf { verify(text) }
        }

        /** Zaps to [me], newest first. [receipts] are only those whose publisher was checked. */
        fun toYou(receipts: List<Receipt>, me: String, since: Long): List<Zap> =
            receipts.filter { it.recipient == me && it.at >= since }.map { r ->
                val anonymous = r.request.isAnonymous
                Zap(
                    r.key, r.sats, r.at, r.request.senderPubkey.takeUnless { anonymous }, r.request.comment, r.request.postId,
                    if (anonymous) Origin.ANONYMOUS else Origin.RECEIPT,
                )
            }.distinctBy { it.key }.sortedByDescending { it.at }

        /**
         * Zaps [me] sent, newest first, each once: this phone's [log], [receipts] whose publisher was checked, and the
         * wallet's history. The wallet is shared by every account here, so its rows count only with a request [me]
         * signed. An anonymous one could be anybody's.
         */
        fun sent(
            log: List<Logged>,
            receipts: List<Receipt>,
            wallet: List<WalletTransaction>,
            me: String,
            since: Long,
            verify: (String) -> Boolean,
        ): List<Zap> {
            val out = LinkedHashMap<String, Zap>()
            fun add(key: String, sats: Long, at: Long, request: ZapDetail) {
                if (at < since || request.isAnonymous || request.senderPubkey != me) return
                out.getOrPut(key) { Zap(key, sats, at, request.recipientPubkey, request.comment, request.postId) }
            }
            for (r in receipts) add(r.key, r.sats, r.at, r.request)
            for (tx in wallet) {
                if (tx.direction != WalletTransaction.Direction.OUTGOING || tx.state != WalletTransaction.State.SETTLED) continue
                val request = tx.zap?.requestJson?.let { signedRequest(it, tx.amountSats, verify) } ?: continue
                add(tx.paymentHash ?: continue, tx.amountSats, tx.settledAt ?: tx.createdAt, request)
            }
            for (z in log) {
                if (z.at < since) continue
                out[z.hash] = out[z.hash]?.copy(sats = z.sats, at = z.at) ?: Zap(z.hash, z.sats, z.at, origin = Origin.LOG)
            }
            return out.values.sortedByDescending { it.at }
        }
    }
}
