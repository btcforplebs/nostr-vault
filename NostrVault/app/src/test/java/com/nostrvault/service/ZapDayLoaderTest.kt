package com.nostrvault.service

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.DashboardEvent
import com.nostrvault.data.model.FakeZaps
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.ZapDay
import com.nostrvault.relay.HavenConfig
import com.nostrvault.util.WalletTransaction
import com.nostrvault.util.ZapDetail
import io.mockk.coEvery
import io.mockk.coVerify
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Which relays' word counts, who may publish a receipt, and when a side says "Couldn't check". */
class ZapDayLoaderTest {
    private val z = FakeZaps
    private val nostr = mockk<NostrService>(relaxed = true)
    private val nwc = mockk<NWCService>(relaxed = true)
    private val log = mockk<SentZapLog> { coEvery { sent(any(), any()) } answers { logged } }
    private val store = mockk<ConfigStore>(relaxed = true)
    private var logged = emptyList<ZapDay.Logged>()
    private var publisher: ZapValidationService.Publisher = ZapValidationService.Publisher.Known(z.service)
    private val toMe = mutableListOf<DashboardEvent>()
    private val byMe = mutableListOf<DashboardEvent>()
    /** The relays that answer. */
    private var up: (String) -> Boolean = { true }
    private val askedForMine = mutableListOf<String>()

    private fun json(e: DashboardEvent): JsonObject = buildJsonObject {
        put("id", e.id); put("pubkey", e.pubkey); put("kind", e.kind); put("created_at", e.createdAt); put("content", e.content)
        put("tags", JsonArray(e.tags.map { t -> JsonArray(t.map(::JsonPrimitive)) })); put("sig", "signed")
    }

    private fun loader(config: HavenConfig = HavenConfig(ownerNpub = "npub1me", feedRelays = listOf("wss://a.example"), nwcURI = "nostr+walletconnect://x")): ZapDayLoader {
        every { store.config } returns MutableStateFlow(config)
        every { nostr.profiles } returns MutableStateFlow(listOf(z.me, z.alice, z.bob).associateWith { FeedProfile(pubkey = it) })
        every { nostr.relayLists } returns MutableStateFlow(emptyMap())
        coEvery { nostr.queryRawEvents(any(), any(), any(), any(), any()) } coAnswers {
            val filter = firstArg<List<String>>().single()
            val relays = secondArg<List<String>>().filter(up)
            if ("#p" in filter) askedForMine += secondArg<List<String>>()
            if (relays.isEmpty()) emptyList() else {
                @Suppress("UNCHECKED_CAST") (args[3] as (() -> Unit)?)?.invoke()
                (if ("#p" in filter) toMe else byMe).map(::json)
            }
        }
        return ZapDayLoader(nostr, store, nwc, log, verify = z.signed, publisherOf = { publisher }, hasNWC = { !config.nwcURI.isNullOrBlank() })
    }

    private fun day(l: ZapDayLoader = loader()) = runBlocking { l.load(z.me, z.SINCE).day }

    @Test fun `a made-up receipt adds nothing`() {
        toMe += z.receipt(z.me, 21, z.request(z.alice, z.me))
        toMe += z.receipt(z.me, 1_000_000, z.request(z.stranger, z.me), seed = 'x', by = z.stranger)
        assertEquals(21L, day().satsToYou)
        byMe += z.receipt(z.alice, 1_000_000, z.request(z.me, z.alice), by = z.stranger)
        assertEquals(0L, day().satsSent)
    }

    @Test fun `the vault's inbox is asked for zaps to you`() {
        val config = HavenConfig(ownerNpub = "npub1me")
        day(loader(config))
        assertTrue(config.localInboxURL!! in askedForMine)
    }

    @Test fun `nobody answered is couldn't check, an empty answer is 0`() {
        assertEquals(ZapDay(emptyList(), emptyList()), day())
        up = { false }
        assertEquals(ZapDay(null, null), day())
    }

    @Test fun `offline, the vault answers for zaps to you but not for zaps you sent`() {
        up = { "127.0.0.1" in it }
        assertEquals(ZapDay(emptyList(), null), day())
        logged = listOf(ZapDay.Logged(z.hash('z'), 21, z.NOW - 5))
        assertEquals("this phone's log is an answer", 21L, day().satsSent)
    }

    @Test fun `receipts nobody can vouch for`() {
        toMe += z.receipt(z.me, 21, z.request(z.alice, z.me))
        publisher = ZapValidationService.Publisher.Unreachable
        assertNull("couldn't ask your zap service", day().satsToYou)
        publisher = ZapValidationService.Publisher.None
        assertEquals("you have none", 0L, day().satsToYou)
    }

    @Test fun `the wallet adds what only it knows, and its failure changes nothing`() = runBlocking {
        logged = listOf(ZapDay.Logged(z.hash('z'), 21, z.NOW - 5))
        val l = loader()
        val found = l.load(z.me, z.SINCE)
        fun tx(sats: Long, seed: Char) = WalletTransaction(
            "$seed", WalletTransaction.Direction.OUTGOING, WalletTransaction.State.SETTLED, sats, 0, null, z.NOW - 9, z.NOW - 9, z.hash(seed),
            zap = ZapDetail.fromZapRequest(z.request(z.me, z.alice)),
        )
        coEvery { nwc.listTransactions(any(), any(), any()) } returns listOf(tx(21, 'z'), tx(100, 'x'))
        assertEquals(121L, l.withWallet(found)!!.satsSent)
        coEvery { nwc.listTransactions(any(), any(), any()) } throws NWCTimeoutException()
        assertNull(l.withWallet(found))
        coVerify(exactly = 0) { nwc.payInvoice(any(), any(), any(), any()) }
    }
}
