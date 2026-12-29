package com.nostrvault.service

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.relay.HavenBridge
import com.nostrvault.relay.HavenConfig
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.unmockkObject
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.net.InetAddress
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicInteger

/**
 * Paying an invoice from a card, with the real [NWCService] and a pretend
 * wallet on this machine: the payment outlives the card, and Pay isn't offered
 * again until it is clear that nothing was paid.
 */
class InvoicePaymentsTest {
    private val preimage = "ab".repeat(32)
    private val hash = java.security.MessageDigest.getInstance("SHA-256")
        .digest(ByteArray(32) { 0xab.toByte() }).joinToString("") { "%02x".format(it) }
    private val invoice = invoiceFor(hash)
    private val other = invoiceFor("12".repeat(32))

    /** An invoice with this payment hash and a zeroed signature. */
    private fun invoiceFor(hash: String): String {
        val bits = hash.chunked(2).joinToString("") { it.toInt(16).toString(2).padStart(8, '0') } + "0000"
        val words = bits.chunked(5).map { "qpzry9x8gf2tvdw0s3jn54khce6mua7l"[it.toInt(2)] }.joinToString("")
        return "lnbc1" + "q".repeat(7) + "pp5" + words + "q".repeat(110)
    }

    private val paid = """{"result":{"preimage":"$preimage"}}"""
    private val noProof = """{"result":{}}"""
    private fun error(code: String) = """{"error":{"code":"$code","message":"no: $code"}}"""
    private fun listed(hash: String, type: String = "outgoing", state: String = "settled") =
        """{"result":{"transactions":[{"type":"$type","state":"$state","payment_hash":"$hash","amount":1000,"created_at":5}]}}"""

    // ── The pretend wallet ──

    private val server = MockWebServer()
    private val asked = CopyOnWriteArrayList<Pair<String, JsonObject>>()
    @Volatile private var payReply: CompletableDeferred<String> = CompletableDeferred()
    @Volatile private var historyReply = """{"result":{"transactions":[]}}"""
    private val wallet = "a".repeat(64)
    private val config = MutableStateFlow(HavenConfig())
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val ids = AtomicInteger()
    /** How often each request came in, and what the wallet says to one that comes a second time. */
    private val copies = java.util.concurrent.ConcurrentHashMap<String, AtomicInteger>()
    @Volatile private var secondCopy: String? = null
    /** How long the relay takes to answer a connection. */
    @Volatile private var openDelayMs = 0L

    private inner class FakeWallet(private val name: String) : WebSocketListener() {
        override fun onMessage(webSocket: WebSocket, text: String) {
            val frame = Json.parseToJsonElement(text).jsonArray
            if (frame[0].jsonPrimitive.content != "EVENT") return
            val id = frame[1].jsonObject["id"]!!.jsonPrimitive.content
            val copy = copies.getOrPut(id) { AtomicInteger() }.incrementAndGet()
            val request = Json.parseToJsonElement(frame[1].jsonObject["content"]!!.jsonPrimitive.content).jsonObject
            asked += name to request
            if (name == "silent") return
            scope.launch {
                val reply = if (request["method"]!!.jsonPrimitive.content == "pay_invoice") (secondCopy.takeIf { copy == 2 } ?: payReply.await()) else historyReply
                webSocket.send("""["EVENT","nwc-${id.take(8)}",{"id":"r","kind":23195,"pubkey":"$wallet","tags":[["e","$id"]],"content":${JsonPrimitive(reply)}}]""")
            }
        }

        override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
            webSocket.close(1000, null)
        }
    }

    private fun link(name: String) = "nostr+walletconnect://$wallet?relay=ws://127.0.0.1:${server.port}/$name&secret=${"1".repeat(64)}"
    private fun asked(method: String) = asked.filter { it.second["method"]!!.jsonPrimitive.content == method }

    @Before fun setUp() {
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest) =
                MockResponse().withWebSocketUpgrade(FakeWallet(request.path!!.trim('/'))).also { Thread.sleep(openDelayMs) }
        }
        server.start(InetAddress.getByName("127.0.0.1"), 0)
        config.value = HavenConfig(nwcURI = link("mine"))
        mockkObject(HavenBridge, NIP04Service, EventPublisher)
        every { HavenBridge.verifyEvent(any()) } returns true
        every { NIP04Service.encrypt(any(), any(), any()) } answers { firstArg() }
        every { NIP04Service.decrypt(any(), any(), any()) } answers { firstArg() }
        every { EventPublisher.signWithGoBackend(any(), any()) } answers {
            val event = Json.parseToJsonElement(firstArg<String>()).jsonObject
            JsonObject(event + ("id" to JsonPrimitive(ids.incrementAndGet().toString().padStart(64, '0')))).toString()
        }
    }

    @After fun tearDown() {
        scope.cancel()
        unmockkObject(HavenBridge, NIP04Service, EventPublisher)
        server.shutdown()
    }

    private val store = mockk<ConfigStore> { every { config } returns this@InvoicePaymentsTest.config }
    private val nwc by lazy { NWCService(store).apply { publicKeyOf = { "b".repeat(64) } } }

    private fun payments(waits: List<Long> = listOf(50, 50, 50)) = InvoicePayments(
        wallet = { config.value.nwcURI },
        payInvoice = { nwc.payInvoice(it) },
        history = { nwc.listTransactions(uri = it) },
        scope = scope,
        waits = waits,
    )

    private fun InvoicePayments.of(invoice: String) = states.value[invoice] ?: PayState.Idle
    private suspend fun InvoicePayments.until(invoice: String, what: (PayState) -> Boolean): PayState =
        withTimeout(10_000) { states.first { what(it[invoice] ?: PayState.Idle) }[invoice]!! }
    private suspend fun untilAsked(method: String, times: Int = 1) = withTimeout(10_000) { while (asked(method).size < times) delay(10) }

    // ── The payment and the card ──

    @Test fun itFinishesAfterTheCardHasGone() = runBlocking<Unit> {
        val payments = payments()
        val card = CoroutineScope(Job() + Dispatchers.Default)
        card.launch { payments.pay(invoice); payments.states.collect {} }
        untilAsked("pay_invoice")
        card.cancel()
        assertEquals("the next card of it", PayState.Paying, payments.of(invoice))
        payments.pay(invoice)
        payReply.complete(paid)
        payments.until(invoice) { it == PayState.Paid }
        payments.pay(invoice)
        delay(200)
        assertEquals("asked once", 1, asked("pay_invoice").size)
        assertEquals("one that went well needs no looking", 0, asked("list_transactions").size)
        assertEquals("other invoices are their own", PayState.Idle, payments.of(other))
    }

    @Test fun twoCardsConfirmedAtOncePayOnce() = runBlocking<Unit> {
        val calls = java.util.concurrent.ConcurrentHashMap<String, AtomicInteger>()
        val payments = InvoicePayments(
            { "wallet" }, { calls.getOrPut(it) { AtomicInteger() }.incrementAndGet() }, { emptyList() }, scope,
        )
        val invoices = List(3_000) { "invoice$it" }
        val together = java.util.concurrent.CyclicBarrier(4)
        List(4) { kotlin.concurrent.thread { for (one in invoices) { together.await(); payments.pay(one) } } }.forEach { it.join() }
        withTimeout(20_000) { payments.states.first { all -> all.size == invoices.size && all.values.all { it == PayState.Paid } } }
        delay(200)
        assertEquals(emptyMap<String, AtomicInteger>(), calls.filterValues { it.get() != 1 })
    }

    /** As the app builds it: the linked wallet is asked, and none without a link. */
    @Test fun theAppsOwnOnePaysFromTheLinkedWallet() = runBlocking<Unit> {
        val status = WalletStatus(config, MutableStateFlow("me"), { true }, CoroutineScope(scope.coroutineContext + Dispatchers.Unconfined))
        val payments = InvoicePayments(nwc, status, store)
        payReply.complete(paid)
        payments.pay(invoice)
        payments.until(invoice) { it == PayState.Paid }
        assertEquals(listOf("mine"), asked.map { it.first })
        assertEquals(invoice, asked[0].second["params"]!!.jsonObject["invoice"]!!.jsonPrimitive.content)
        config.value = HavenConfig(nwcURI = " ")
        payments.pay(other)
        payments.until(other) { it is PayState.Failed }
        assertEquals(1, asked.size)
    }

    // ── What the wallet says ──

    @Test fun aRefusalOffersPayAgain() = runBlocking<Unit> {
        payReply.complete(error("INSUFFICIENT_BALANCE"))
        val payments = payments()
        payments.pay(invoice)
        assertEquals(PayState.Failed("no: INSUFFICIENT_BALANCE"), payments.until(invoice) { it is PayState.Failed })
        payReply = CompletableDeferred(paid)
        payments.pay(invoice)
        payments.until(invoice) { it == PayState.Paid }
        assertEquals(2, asked("pay_invoice").size)
    }

    @Test fun oneThatNeverLeftOffersPayAgain() = runBlocking<Unit> {
        every { NIP04Service.encrypt(any(), any(), any()) } returns null
        val payments = payments()
        payments.pay(invoice)
        payments.until(invoice) { it is PayState.Failed }
        assertEquals(0, asked.size)
    }

    @Test fun withoutAWalletNothingIsAsked() = runBlocking<Unit> {
        config.value = HavenConfig()
        val payments = payments()
        payments.pay(invoice)
        assertEquals(PayState.Failed("Connect a wallet in the Wallet tab to pay invoices here."), payments.until(invoice) { it is PayState.Failed })
    }

    @Test fun anUnclearAnswerIsNeverPaidAgain() = runBlocking<Unit> {
        for (reply in listOf(noProof, error("OTHER"), error("INTERNAL"), error("SOMETHING_NEW"), """{"error":{"message":"no code"}}""")) {
            asked.clear()
            payReply = CompletableDeferred(reply)
            val payments = payments()
            payments.pay(invoice)
            payments.until(invoice) { it == PayState.Unclear(looking = true) }
            payments.pay(invoice)
            payments.until(invoice) { it == PayState.Unclear(looking = false) }
            payments.pay(invoice)
            delay(100)
            assertEquals(reply, 1, asked("pay_invoice").size)
            assertEquals("looked each time", 3, asked("list_transactions").size)
        }
    }

    @Test fun silenceAndALostConnectionAreUnclear() {
        assertFalse(InvoicePayments.nothingPaid(NWCTimeoutException()))
        assertFalse(InvoicePayments.nothingPaid(NWCNoPreimageException()))
        assertFalse(InvoicePayments.nothingPaid(java.io.IOException("reset")))
        assertFalse(InvoicePayments.nothingPaid(kotlinx.coroutines.CancellationException("gone")))
        assertTrue(InvoicePayments.nothingPaid(NWCNotSentException("no wallet")))
        for (code in InvoicePayments.REFUSED + "payment_failed") assertTrue(code, InvoicePayments.nothingPaid(NWCWalletException(code, "no")))
        for (state in listOf(PayState.Paying, PayState.Paid, PayState.Unclear(true), PayState.Unclear(false))) assertFalse(state.mayPay)
    }

    /** The codes are the same ones as on iPhone and Mac. */
    @Test fun theRefusalsAreTheSameAsOnIPhone() {
        val swift = java.io.File("../../HavenApp/HavenApp/Models/NWCReply.swift").readText()
        val list = swift.substringAfter("static let refusedCodes: Set<String> = [").substringBefore("]")
        assertEquals(Regex("\"([A-Z_]+)\"").findAll(list).map { it.groupValues[1] }.toSet(), InvoicePayments.REFUSED)
    }

    /** Back from Zeus the request goes out again: that copy refused says nothing about the first, still paying. */
    @Test fun aSecondCopyRefusedIsUnclearWhateverItsCode() = runBlocking<Unit> {
        config.value = HavenConfig(nwcURI = link("zeus"), nwcWalletApp = "zeus")
        secondCopy = error("PAYMENT_FAILED")
        val payments = payments(waits = List(100) { 100L })
        payments.pay(invoice)
        untilAsked("pay_invoice")
        withTimeout(10_000) { ZeusWait.shared.showing.first { it } }
        ZeusWait.shared.appReturned()
        withTimeout(20_000) { payments.states.first { it[invoice] != PayState.Paying } }
        assertEquals(PayState.Unclear(looking = true), payments.of(invoice))
        payments.pay(invoice)
        assertEquals("the one request, twice", listOf(2), copies.filterKeys { id -> id == copies.keys.min() }.values.map { it.get() })
        assertEquals(2, asked("pay_invoice").size)
        historyReply = listed(hash)
        payments.until(invoice) { it == PayState.Paid }
    }

    /** Only the first copy went out and was refused: nothing was paid. */
    @Test fun withZeusARefusalOfTheOnlyCopyIsClear() = runBlocking<Unit> {
        config.value = HavenConfig(nwcURI = link("zeus"), nwcWalletApp = "zeus")
        payReply.complete(error("PAYMENT_FAILED"))
        val payments = payments()
        payments.pay(invoice)
        assertEquals(PayState.Failed("no: PAYMENT_FAILED"), payments.until(invoice) { it is PayState.Failed })
    }

    /** The relay answers late: the request waits for the connection and goes out once. */
    @Test fun itGoesOutOnceTheConnectionIsOpen() = runBlocking<Unit> {
        openDelayMs = 1_500
        payReply.complete(paid)
        val payments = payments()
        payments.pay(invoice)
        delay(700)
        assertEquals(0, asked.size)
        payments.until(invoice) { it == PayState.Paid }
        assertEquals(1, asked("pay_invoice").size)
    }

    /** No connection for the whole wait: nothing was sent, and nothing goes out when one opens after it. */
    @Test fun withoutAConnectionNothingWasSent() = runBlocking<Unit> {
        openDelayMs = 3_000
        val late = runCatching { nwc.getBalance(timeoutMs = 1_000) }.exceptionOrNull()
        assertEquals(false, (late as? NWCTimeoutException)?.sent)
        delay(3_500)
        assertEquals("nothing left later", 0, asked.size)
        openDelayMs = 0
        assertEquals(true, (runCatching { nwc.getBalance(uri = link("silent"), timeoutMs = 1_000) }.exceptionOrNull() as? NWCTimeoutException)?.sent)
        assertEquals("pay_invoice then says so", true, Regex("""if \(e\.sent\) throw e\s+throw NWCNotSentException""")
            .containsMatchIn(java.io.File("src/main/java/com/nostrvault/service/NWCService.kt").readText()))
    }

    // ── Looking in the wallet's history ──

    @Test fun oneTheHistoryListsAsPaidIsPaid() = runBlocking<Unit> {
        payReply.complete(noProof)
        val payments = payments(waits = List(100) { 50L })
        payments.pay(invoice)
        untilAsked("list_transactions", 2)
        assertEquals(PayState.Unclear(looking = true), payments.of(invoice))
        historyReply = listed(hash)
        payments.until(invoice) { it == PayState.Paid }
        val looked = asked("list_transactions").size
        delay(300)
        assertEquals("it stops looking", looked, asked("list_transactions").size)
    }

    @Test fun nothingElseInTheHistoryCounts() = runBlocking<Unit> {
        payReply.complete(noProof)
        for (entry in listOf(listed("12".repeat(32)), listed(hash, type = "incoming"), listed(hash, state = "pending"), listed(hash, state = "failed"))) {
            historyReply = entry
            val payments = payments()
            payments.pay(invoice)
            assertEquals(entry, PayState.Unclear(looking = false), payments.until(invoice) { it == PayState.Paid || it == PayState.Unclear(false) })
        }
    }

    @Test fun aWalletThatSharesNoHistoryIsAskedOnce() = runBlocking<Unit> {
        payReply.complete(noProof)
        historyReply = error("RESTRICTED")
        val payments = payments()
        payments.pay(invoice)
        payments.until(invoice) { it == PayState.Unclear(looking = false) }
        assertEquals(1, asked("list_transactions").size)
    }

    @Test fun afterASwitchTheWalletThatWasAskedToPayIsTheOneReAsked() = runBlocking<Unit> {
        val payments = payments()
        payments.pay(invoice)
        untilAsked("pay_invoice")
        config.value = HavenConfig(nwcURI = link("another"))
        payReply.complete(noProof)
        payments.until(invoice) { it == PayState.Unclear(looking = true) }
        payments.pay(invoice)
        payments.until(invoice) { it == PayState.Unclear(looking = false) }
        assertEquals(1, asked("pay_invoice").size)
        assertEquals(setOf("mine"), asked.map { it.first }.toSet())
    }

    @Test fun itLooksForADayAndNotOften() {
        val waits = InvoicePayments.LOOK_AGAIN_MS
        assertTrue(waits.sum() in 86_400_000L..90_000_000L)
        assertTrue(waits.zipWithNext().all { (a, b) -> a <= b } && waits.first() >= 5_000)
    }
}
