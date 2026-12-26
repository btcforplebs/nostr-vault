package com.nostrvault.service.audio

import android.content.Context
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.service.LNURLPayResponse
import com.nostrvault.service.LNURLService
import com.nostrvault.service.NWCService
import com.nostrvault.service.NWCTimeoutException
import com.nostrvault.service.NWCWalletException
import com.nostrvault.service.NostrService
import com.nostrvault.service.WalletState
import com.nostrvault.service.WalletStatus
import com.nostrvault.service.audio.ValueStreamLedger.Answer
import com.nostrvault.service.audio.ValueStreamLedger.Sent
import com.nostrvault.service.groups.FakePrefs
import com.nostrvault.service.music.PlayerTrack
import com.nostrvault.util.WalletTransaction
import com.nostrvault.util.WalletTransaction.Direction
import com.nostrvault.util.WalletTransaction.State
import io.mockk.coEvery
import io.mockk.coVerify
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.unmockkObject
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import kotlinx.serialization.json.Json
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/** A streaming payment with no answer stayed in flight for good: that person was never paid again and it used up the caps. */
@OptIn(ExperimentalCoroutinesApi::class)
class ValueStreamUnansweredTest {
    private val author = "a".repeat(64)
    private val address = "artist@ln.example"
    private val amy = "b".repeat(64)
    private val ben = "c".repeat(64)
    private val account = MutableStateFlow(amy)
    /** What the ledger keeps Amy's sats for [address] under. */
    private val key = ValueStreamLedger.key(amy, address)
    /** 500 sats, payment hash 000102…1f. */
    private val cup = java.io.File("src/test/java/com/nostrvault/util/NoteInvoicesTest.kt").readText()
        .substringAfter("private val cup = \"").substringBefore("\"")
    private val hash = (0..31).joinToString("") { "%02x".format(it) }
    private val prefs = FakePrefs()
    private val nwc = mockk<NWCService>(relaxed = true)
    private val track = PlayerTrack(
        id = "song", title = "Song", artist = "Artist", artworkUrl = null, audioUrl = "https://a.example/s.mp3", durationSec = 100,
        source = AudioSource.NostrTrack("36787:$author:s"),
    )

    @Before fun setUp() {
        Dispatchers.setMain(Dispatchers.Unconfined)
        mockkObject(LNURLService)
        coEvery { LNURLService.resolveAddress(any()) } returns LNURLPayResponse(
            callback = "https://ln.example/cb", maxSendable = 100_000_000_000, minSendable = 1_000, metadata = "[]", tag = "payRequest",
        )
        coEvery { LNURLService.fetchInvoice(any(), any(), any(), any()) } returns cup
        coEvery { nwc.listTransactions(any(), any()) } returns emptyList()
    }

    @After fun tearDown() {
        unmockkObject(LNURLService)
        Dispatchers.resetMain()
    }

    private fun save(l: ValueStreamLedger) {
        prefs.map["settings"] = """{"enabled":true,"satsPerMinute":10,"capPerEpisode":5000,"capPerDay":5000}"""
        prefs.map.remove("accounts")
        ValueStreamSwitches.convertOnce(prefs) { listOf(amy, ben) }
        prefs.map["ledger"] = Json.encodeToString(ValueStreamLedger.serializer(), l)
    }

    private fun saved() = Json.decodeFromString(ValueStreamLedger.serializer(), prefs.map["ledger"] as String)

    /** The app started afresh, on what is saved. */
    private fun service(): ValueStreamService {
        val context = mockk<Context>()
        every { context.getSharedPreferences(any(), any()) } returns prefs
        val nostr = mockk<NostrService>(relaxed = true)
        every { nostr.profiles } returns MutableStateFlow(mapOf(author to FeedProfile(pubkey = author, lud16 = address)))
        val wallet = mockk<WalletStatus>()
        every { wallet.current() } returns WalletState(hasNWC = true, canSign = true)
        val store = mockk<ConfigStore>()
        every { store.activeAccountHexPubkey } returns account
        return ValueStreamService(context, nostr, mockk(relaxed = true), mockk(relaxed = true), nwc, wallet, store)
    }

    private fun ValueStreamService.play() {
        observe(track, 0.0, 1.0, true)
        val end = System.currentTimeMillis() + 5_000
        ended(track)
        while (busy() && System.currentTimeMillis() < end) Thread.sleep(5)
    }

    private fun ValueStreamService.busy(): Boolean =
        ValueStreamService::class.java.getDeclaredField("settling").apply { isAccessible = true }.getBoolean(this)

    private fun now() = ValueStreamService.now()
    private fun owed(msat: Long) = ValueStreamLedger(owed = mapOf(key to ValueStreamLedger.Owed(msat = msat, since = now())))
    private fun out(paymentHash: String?, at: Long = now()) =
        owed(500_000).markInFlight(key, 500_000, Sent("song", "d", at)).let { if (paymentHash == null) it else it.paying(key, paymentHash) }

    private fun row(state: State, paymentHash: String = hash, direction: Direction = Direction.OUTGOING, at: Long = now()) = WalletTransaction(
        id = paymentHash, direction = direction, state = state, amountSats = 500, feeSats = 2, description = null,
        createdAt = at, settledAt = null, paymentHash = paymentHash,
    )

    @Test fun `the wallet is asked how an unanswered payment ended`() {
        save(out(hash))
        coEvery { nwc.listTransactions(any(), any()) } returnsMany listOf(listOf(row(State.SETTLED)), emptyList())
        service().play()
        assertTrue(saved().owed.isEmpty())
        assertEquals("counted where it was sent, fee included", 502L, saved().paidPerEpisode["song"])
        coVerify(exactly = 0) { nwc.payInvoice(any(), any(), any()) }
    }

    @Test fun `with no answer nothing changes and nothing is paid`() {
        save(out(hash))
        service().play()
        assertEquals(500_000L, saved().owed[key]?.inFlightMsat)
        coEvery { nwc.listTransactions(any(), any()) } throws NWCWalletException("NOT_IMPLEMENTED", "no")
        service().play()
        assertEquals(500_000L, saved().owed[key]?.inFlightMsat)
        coVerify(exactly = 0) { nwc.payInvoice(any(), any(), any()) }
    }

    @Test fun `the app stopped before the wallet was asked, so it is owed again`() {
        save(out(null))
        service().play()
        assertEquals(500_000L, saved().owed[key]?.msat)
        assertTrue(saved().sent.isEmpty())
    }

    @Test fun `an amount stuck by an older version clears and is never paid`() {
        save(owed(500_000).markInFlight(key, 500_000))
        service().play()
        assertTrue(saved().owed.isEmpty())
        service().play()
        coVerify(exactly = 0) { nwc.payInvoice(any(), any(), any()) }
    }

    @Test fun `one sent before accounts were kept apart is still found, and not paid again`() {
        val old = ValueStreamLedger(owed = mapOf(address to ValueStreamLedger.Owed(msat = 500_000, since = now())))
            .markInFlight(address, 500_000, Sent("song", "d", now())).paying(address, hash)
        save(old)
        service().play()
        assertEquals("no answer yet", 500_000L, saved().owed[key]?.inFlightMsat)
        assertEquals("its hash moved along", hash, saved().sent[key]?.paymentHash)
        assertNull(saved().sent[address])
        coEvery { nwc.listTransactions(any(), any()) } returnsMany listOf(listOf(row(State.SETTLED)), emptyList())
        service().play()
        assertTrue(saved().owed.isEmpty())
        assertTrue(saved().sent.isEmpty())
        assertEquals(502L, saved().paidPerEpisode["song"])
        coVerify(exactly = 0) { nwc.payInvoice(any(), any(), any()) }
    }

    @Test fun `two accounts owing the same person each keep their own payment`() {
        val bens = ValueStreamLedger.key(ben, address)
        val l = out(hash)
        save(l.copy(owed = l.owed + (bens to ValueStreamLedger.Owed(msat = 500_000, since = now()))))
        account.value = ben
        coEvery { nwc.payInvoice(any(), any(), any()) } returns "preimage"
        service().play()
        coVerify(exactly = 1) { nwc.payInvoice(any(), any(), any()) }
        coVerify { LNURLService.resolveAddress(address) }
        assertNull("Ben's is paid", saved().owed[bens])
        assertNull(saved().sent[bens])
        assertEquals("Amy's still has no answer", 500_000L, saved().owed[key]?.inFlightMsat)
        assertEquals(hash, saved().sent[key]?.paymentHash)
    }

    @Test fun `the payment hash is saved before the wallet is asked`() {
        save(owed(500_000))
        var onDisk: Sent? = null
        coEvery { nwc.payInvoice(any(), any(), any()) } coAnswers {
            onDisk = saved().sent[key]
            throw NWCTimeoutException()
        }
        service().play()
        assertEquals(hash, onDisk?.paymentHash)
        assertEquals("still out", 500_000L, saved().owed[key]?.inFlightMsat)
        // The app starts again: it is asked about, not paid again.
        service().play()
        coVerify(exactly = 1) { nwc.payInvoice(any(), any(), any()) }
        coVerify { nwc.listTransactions(any(), any()) }
    }

    @Test fun `a payment the wallet lists as failed is not paid a second time`() {
        save(owed(500_000))
        coEvery { nwc.payInvoice(any(), any(), any()) } throws NWCWalletException("PAYMENT_FAILED", "no route")
        coEvery { nwc.listTransactions(any(), any()) } returnsMany listOf(listOf(row(State.FAILED)), emptyList())
        // The app starts again each time, so the wallet's history is asked each time.
        repeat(3) { service().play() }
        coVerify(exactly = 1) { nwc.payInvoice(any(), any(), any()) }
        assertEquals("still out", 500_000L, saved().owed[key]?.inFlightMsat)
    }

    @Test fun `it isn't paid when it couldn't be saved first`() = runBlocking {
        var paid = false
        val r = ValueStreamPayer.settle(address, 500_000, "S", "E", willPay = { false }) { paid = true }
        assertTrue(r is ValueStreamPayer.Outcome.NotNow)
        assertEquals(false, paid)
    }

    @Test fun `only a definite answer ends it`() {
        val sent = Sent("e", "d", at = 1_000, paymentHash = hash)
        fun answer(vararg states: State, now: Long = 1_060) = ValueStreamLedger.answer(sent, states.map { row(it) }, now)
        assertEquals(Answer.PAID, answer(State.SETTLED))
        assertEquals("a retry paid it", Answer.PAID, answer(State.FAILED, State.SETTLED))
        assertEquals("a failed row can still turn into a paid one", Answer.UNCLEAR, answer(State.FAILED))
        assertEquals("one try is still open", Answer.UNCLEAR, answer(State.FAILED, State.PENDING))
        assertEquals(Answer.UNCLEAR, answer(State.PENDING))
        assertEquals(Answer.UNCLEAR, answer())
        val nextDay = 1_000 + ValueStreamLedger.UNANSWERED_SEC
        assertEquals(Answer.OVER_UNKNOWN, answer(now = nextDay))
        assertEquals("let go, never owed again", Answer.OVER_UNKNOWN, answer(State.FAILED, now = nextDay))
        assertEquals(Answer.PAID, answer(State.SETTLED, now = nextDay))
    }

    @Test fun `one nobody can answer for is let go after a day, counted and not owed again`() {
        val l = out(hash).ended(key, Answer.OVER_UNKNOWN)
        assertTrue(l.owed.isEmpty())
        assertTrue(l.sent.isEmpty())
        assertEquals("it may have been paid", 500L, l.paidPerEpisode["song"])
    }

    @Test fun `history is read back to when it was sent, for this payment only`() = runBlocking {
        val other = "f".repeat(64)
        val pages = listOf(
            listOf(row(State.SETTLED, other, at = 9_000), row(State.SETTLED, direction = Direction.INCOMING, at = 8_900)),
            listOf(row(State.FAILED, at = 8_000)),
            listOf(row(State.SETTLED, other, at = 1_000)),
            listOf(row(State.SETTLED, at = 10)),
        )
        val offsets = mutableListOf<Int>()
        val found = ValueStreamPayer.inHistory(setOf(hash), since = 8_000) { offsets += it; pages[offsets.size - 1] }
        assertEquals(listOf(0, 2, 3), offsets)
        assertEquals(listOf(State.FAILED), found[hash]?.map { it.state })
        assertNull(found[other])
    }
}
