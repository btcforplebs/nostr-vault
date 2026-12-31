package com.nostrvault.data.model

import com.nostrvault.util.Bolt11
import com.nostrvault.util.WalletTransaction
import com.nostrvault.util.ZapDetail
import kotlinx.serialization.json.add
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

/** Made-up zaps for the dashboard's tests. No key signs anything here: "signed" is a word in the request. */
internal object FakeZaps {
    const val NOW = 1_800_000_000L
    const val SINCE = NOW - FeedDashboardSnapshot.WINDOW_SECONDS
    val me = "f".repeat(64)
    val alice = "a".repeat(64)
    val bob = "b".repeat(64)
    val service = "5".repeat(64)
    val stranger = "d".repeat(64)

    /** An invoice for [sats] whose payment hash comes from [seed]. Its signature is empty. */
    fun invoice(sats: Long, seed: Char = 'z') = "lnbc${sats * 10}n1" + "q".repeat(7) + "pp5" + "$seed".repeat(52) + "q".repeat(110)

    fun hash(seed: Char) = Bolt11.paymentHash(invoice(21, seed))!!

    fun request(from: String, to: String, sats: Long? = null, signed: Boolean = true, anon: Boolean = false, note: String? = null, words: String = "") =
        buildJsonObject {
            put("kind", 9734); put("pubkey", from); put("content", words); put("sig", if (signed) "signed" else "made up")
            put("tags", buildJsonArray {
                add(buildJsonArray { add("p"); add(to) })
                note?.let { add(buildJsonArray { add("e"); add(it) }) }
                sats?.let { add(buildJsonArray { add("amount"); add("${it * 1000}") }) }
                if (anon) add(buildJsonArray { add("anon") })
            })
        }.toString()

    fun receipt(to: String, sats: Long, request: String?, seed: Char = 'z', by: String = service, at: Long = NOW - 60, id: String = "$seed$by$at", sender: String? = null) =
        DashboardEvent(
            id, by, 9735, at, "",
            listOfNotNull(listOf("p", to), listOf("bolt11", invoice(sats, seed)), request?.let { listOf("description", it) }, sender?.let { listOf("P", it) }),
        )

    val signed: (String) -> Boolean = { "\"signed\"" in it }
}

/** Which zaps count for the dashboard's pill, and that each counts once. */
class ZapDayTest {
    private val z = FakeZaps
    private fun read(e: DashboardEvent) = ZapDay.Receipt.of(e, z.signed)
    private fun toYou(vararg e: DashboardEvent) = ZapDay(toYou = ZapDay.toYou(e.mapNotNull(::read), z.me, z.SINCE)).satsToYou
    private fun sent(log: List<ZapDay.Logged> = emptyList(), receipts: List<DashboardEvent> = emptyList(), wallet: List<WalletTransaction> = emptyList()) =
        ZapDay.sent(log, receipts.mapNotNull(::read), wallet, z.me, z.SINCE, z.signed)

    private fun tx(sats: Long, seed: Char, request: String?, outgoing: Boolean = true, state: WalletTransaction.State = WalletTransaction.State.SETTLED, at: Long = z.NOW - 90) =
        WalletTransaction(
            id = "$seed", direction = if (outgoing) WalletTransaction.Direction.OUTGOING else WalletTransaction.Direction.INCOMING, state = state,
            amountSats = sats, feeSats = 3, description = null, createdAt = at, settledAt = at, paymentHash = z.hash(seed),
            zap = request?.let(ZapDetail::fromZapRequest),
        )

    @Test fun `zaps to me inside the window add up, one payment once`() {
        val one = z.receipt(z.me, 21, z.request(z.alice, z.me))
        assertEquals(121L, toYou(
            one, one,
            z.receipt(z.me, 21, z.request(z.alice, z.me), id = "the same payment, published twice"),
            z.receipt(z.me, 100, z.request(z.bob, z.me, 100), seed = 'x'),
            z.receipt(z.alice, 500, z.request(z.bob, z.alice), seed = 'y'),
            z.receipt(z.me, 500, z.request(z.bob, z.me), seed = 'r', at = z.SINCE - 1),
        ))
    }

    @Test fun `a receipt whose request doesn't hold up is not a zap`() {
        assertNotNull(read(z.receipt(z.me, 21, z.request(z.alice, z.me, 21), sender = z.alice)))
        assertNull("no request", read(z.receipt(z.me, 21, null)))
        assertNull("nobody signed it", read(z.receipt(z.me, 21, z.request(z.alice, z.me, signed = false))))
        assertNull("it paid someone else", read(z.receipt(z.me, 21, z.request(z.alice, z.bob))))
        assertNull("another amount", read(z.receipt(z.me, 5_000, z.request(z.alice, z.me, 21))))
        assertNull("another sender", read(z.receipt(z.me, 21, z.request(z.alice, z.me), sender = z.bob)))
    }

    @Test fun `an anonymous zap to me counts and names nobody`() {
        val zap = ZapDay.toYou(listOfNotNull(read(z.receipt(z.me, 21, z.request(z.stranger, z.me, anon = true)))), z.me, z.SINCE).single()
        assertEquals(ZapDay.Origin.ANONYMOUS, zap.origin)
        assertNull(zap.person)
    }

    @Test fun `log, receipt and wallet of one zap are one zap, with the receipt's name`() {
        val request = z.request(z.me, z.alice, 21, words = "Great photo")
        val zap = sent(
            log = listOf(ZapDay.Logged(z.hash('z'), 21, z.NOW - 100)),
            receipts = listOf(z.receipt(z.alice, 21, request)),
            wallet = listOf(tx(21, 'z', request)),
        ).single()
        assertEquals(listOf(21L, z.NOW - 100, z.alice, "Great photo"), listOf(zap.sats, zap.at, zap.person, zap.comment))
    }

    @Test fun `each source alone is enough`() {
        val rows = sent(
            log = listOf(ZapDay.Logged(z.hash('z'), 1, z.NOW - 10), ZapDay.Logged(z.hash('r'), 999, z.SINCE - 1)),
            receipts = listOf(z.receipt(z.alice, 20, z.request(z.me, z.alice), seed = 'x')),
            wallet = listOf(tx(300, 'y', z.request(z.me, z.bob, 300))),
        )
        assertEquals(321L, rows.sumOf { it.sats })
        assertEquals("newest first", rows.sortedByDescending { it.at }, rows)
    }

    @Test fun `wallet rows that aren't this account's zaps don't count`() {
        assertEquals(emptyList<ZapDay.Zap>(), sent(wallet = listOf(
            tx(1, 'z', z.request(z.stranger, z.alice, anon = true)),
            tx(2, 'x', z.request(z.me, z.alice, anon = true)),
            tx(3, 'y', z.request(z.bob, z.alice)),
            tx(4, 'r', z.request(z.me, z.alice, signed = false)),
            tx(5, '9', null),
            tx(6, '8', z.request(z.me, z.alice), outgoing = false),
            tx(7, 'g', z.request(z.me, z.alice), state = WalletTransaction.State.PENDING),
            tx(8, 'f', z.request(z.me, z.alice), state = WalletTransaction.State.FAILED),
            tx(9, '2', z.request(z.me, z.alice), at = z.SINCE - 1),
        )))
    }

    @Test fun `not asked is not zero`() {
        assertNull(ZapDay().satsToYou)
        assertEquals(0L, ZapDay(toYou = emptyList()).satsToYou)
    }

    @Test fun `someone you blocked still paid, but isn't named or quoted`() {
        val day = ZapDay(toYou = listOf(ZapDay.Zap("k", 21, z.NOW, z.bob, "words"))).hiding(setOf(z.bob))
        assertEquals(21L, day.satsToYou)
        assertEquals(ZapDay.Zap("k", 21, z.NOW, origin = ZapDay.Origin.BLOCKED), day.toYou!!.single())
    }
}
