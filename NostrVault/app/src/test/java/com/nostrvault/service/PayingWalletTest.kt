package com.nostrvault.service

import androidx.lifecycle.viewModelScope
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.relay.HavenBridge
import com.nostrvault.relay.HavenConfig
import com.nostrvault.service.groups.FakePrefs
import com.nostrvault.shareportal.PayShareTarget
import com.nostrvault.shareportal.ShareIntent
import com.nostrvault.ui.notification.NotificationManager
import com.nostrvault.ui.screens.shareportal.PayReviewViewModel
import com.nostrvault.ui.screens.wallet.WalletViewModel
import io.mockk.coEvery
import io.mockk.coVerify
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.spyk
import io.mockk.unmockkObject
import io.mockk.verify
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.net.InetAddress
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicInteger

/**
 * The wallet linked at the tap pays, or nothing is sent: with the real
 * [NWCService] and two pretend wallets on this machine, "mine" and "other".
 */
@OptIn(ExperimentalCoroutinesApi::class)
class PayingWalletTest {
    private val preimage = "ab".repeat(32)
    private val hash = java.security.MessageDigest.getInstance("SHA-256")
        .digest(ByteArray(32) { 0xab.toByte() }).joinToString("") { "%02x".format(it) }
    private val invoice = run {
        val bits = hash.chunked(2).joinToString("") { it.toInt(16).toString(2).padStart(8, '0') } + "0000"
        fun words(bits: String) = bits.chunked(5).map { "qpzry9x8gf2tvdw0s3jn54khce6mua7l"[it.toInt(2)] }.joinToString("")
        val now = words((System.currentTimeMillis() / 1000).toString(2).padStart(35, '0'))
        "lnbc210n1" + now + "pp5" + words(bits) + "q".repeat(110)
    }

    private val server = MockWebServer()
    /** Which wallet got a request, in order. */
    private val asked = CopyOnWriteArrayList<String>()
    @Volatile private var reply = CompletableDeferred("""{"result":{"preimage":"$preimage"}}""")
    @Volatile private var openDelayMs = 0L
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val walletKey = "a".repeat(64)
    private val config = MutableStateFlow(HavenConfig())
    private val store = mockk<ConfigStore>(relaxed = true) { every { config } returns this@PayingWalletTest.config }
    private val nwc = NWCService(store).apply { publicKeyOf = { "b".repeat(64) } }

    private fun linked(name: String, app: String? = null) = HavenConfig(
        nwcURI = "nostr+walletconnect://$walletKey?relay=ws://127.0.0.1:${server.port}/$name&secret=${"1".repeat(64)}",
        nwcWalletApp = app,
    )

    private inner class FakeWallet(private val name: String) : WebSocketListener() {
        override fun onMessage(webSocket: WebSocket, text: String) {
            val frame = Json.parseToJsonElement(text).jsonArray
            if (frame[0].jsonPrimitive.content != "EVENT") return
            asked += name
            val id = frame[1].jsonObject["id"]!!.jsonPrimitive.content
            scope.launch {
                val content = JsonPrimitive(reply.await())
                webSocket.send("""["EVENT","nwc-${id.take(8)}",{"id":"r","kind":23195,"pubkey":"$walletKey","tags":[["e","$id"]],"content":$content}]""")
            }
        }

        override fun onClosing(webSocket: WebSocket, code: Int, reason: String) { webSocket.close(1000, null) }
    }

    @Before fun setUp() {
        Dispatchers.setMain(Dispatchers.Unconfined)
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest) =
                MockResponse().withWebSocketUpgrade(FakeWallet(request.path!!.trim('/'))).also { Thread.sleep(openDelayMs) }
        }
        server.start(InetAddress.getByName("127.0.0.1"), 0)
        config.value = linked("mine")
        mockkObject(HavenBridge, NIP04Service, EventPublisher, LNURLService)
        val ids = AtomicInteger()
        every { HavenBridge.verifyEvent(any()) } returns true
        every { NIP04Service.encrypt(any(), any(), any()) } answers { firstArg() }
        every { NIP04Service.decrypt(any(), any(), any()) } answers { firstArg() }
        every { EventPublisher.signWithGoBackend(any(), any()) } answers {
            val event = Json.parseToJsonElement(firstArg<String>()).jsonObject
            JsonObject(event + ("id" to JsonPrimitive(ids.incrementAndGet().toString().padStart(64, '0')))).toString()
        }
        coEvery { LNURLService.resolveAddress(any()) } returns address
        coEvery { LNURLService.fetchInvoice(any(), any(), any(), any()) } returns invoice
    }

    @After fun tearDown() {
        scope.cancel()
        unmockkObject(HavenBridge, NIP04Service, EventPublisher, LNURLService)
        server.shutdown()
        Dispatchers.resetMain()
    }

    private val address = LNURLPayResponse(
        callback = "https://example.com/cb", maxSendable = 100_000_000, minSendable = 1_000, metadata = "[]", tag = "payRequest",
    )

    /** Fetching the invoice takes a while; meanwhile the wallet becomes [next]. */
    private fun whileFetching(next: HavenConfig) =
        coEvery { LNURLService.fetchInvoice(any(), any(), any(), any()) } coAnswers { delay(50); config.value = next; invoice }

    private suspend fun untilAsked(times: Int = 1) = withTimeout(10_000) { while (asked.size < times) delay(10) }

    // ── The request itself ──

    @Test fun aWalletGoneBeforeItGoesOutPaysNothing() = runBlocking<Unit> {
        val started = PayingWallet.of(config.value)
        for (next in listOf(linked("other"), HavenConfig(), HavenConfig(nwcURI = " "))) {
            config.value = next
            assertTrue(runCatching { nwc.payInvoice(invoice, started = started) }.exceptionOrNull() is NWCWalletChangedException)
        }
        config.value = linked("mine")
        assertEquals(preimage, nwc.payInvoice(invoice, started = started))
        assertEquals(listOf("mine"), asked)
    }

    @Test fun switchedOrDisconnectedWhileConnectingPaysNothing() = runBlocking<Unit> {
        openDelayMs = 600
        for (next in listOf(linked("other"), HavenConfig())) {
            config.value = linked("mine")
            val pay = scope.async { runCatching { nwc.payInvoice(invoice) } }
            delay(200)
            config.value = next
            assertTrue(withTimeout(10_000) { pay.await() }.exceptionOrNull() is NWCWalletChangedException)
        }
        assertEquals(emptyList<String>(), asked)
    }

    @Test fun onceItIsOutTheAnswerStillCounts() = runBlocking<Unit> {
        val answer = reply.await()
        reply = CompletableDeferred()
        val pay = scope.async { nwc.payInvoice(invoice) }
        untilAsked()
        config.value = linked("other")
        reply.complete(answer)
        assertEquals(preimage, withTimeout(10_000) { pay.await() })
        assertEquals(listOf("mine"), asked)
    }

    @Test fun backFromZeusNoSecondCopyOnceItIsUnlinked() = runBlocking<Unit> {
        val answer = reply.await()
        reply = CompletableDeferred()
        config.value = linked("mine", app = "zeus")
        val pay = scope.async { nwc.payInvoice(invoice) }
        untilAsked()
        withTimeout(10_000) { ZeusWait.shared.showing.first { it } }
        config.value = linked("other")
        ZeusWait.shared.appReturned()
        delay(ZeusWait.RETURN_GRACE_MS + 1_500)
        assertEquals(listOf("mine"), asked)
        reply.complete(answer)
        assertEquals(preimage, withTimeout(10_000) { pay.await() })
    }

    @Test fun afterASilentZapOnlyAStillLinkedAppIsNamed() {
        val zeus = linked("mine", app = "zeus")
        val started = PayingWallet.of(zeus)
        assertEquals(WalletApp.ZEUS, started.appIfUnanswered(zeus))
        for (next in listOf(linked("other", app = "zeus"), HavenConfig())) assertEquals(WalletApp.OTHER, started.appIfUnanswered(next))
    }

    // ── What starts one ──

    @Test fun aZapIsNotPaidByAWalletLinkedAfterTheTap() = runBlocking<Unit> {
        val author = "a".repeat(64)
        val nostr = mockk<NostrService>(relaxed = true) {
            every { profiles } returns MutableStateFlow(mapOf(author to FeedProfile(pubkey = author, lud16 = "bob@example.com")))
        }
        val zaps = ZapSendService(nostr, nwc, store, mockk(relaxed = true), mockk(relaxed = true))
        for (next in listOf(linked("other"), HavenConfig())) {
            config.value = linked("mine")
            whileFetching(next)
            val error = zaps.zapNote("e".repeat(64), author, 21).exceptionOrNull() as ZapSendService.ZapError.PaymentFailed
            assertTrue("it may be zapped again", error.notPaid)
            assertEquals(NWCWalletChangedException.WORDS, error.detail)
        }
        assertEquals(emptyList<String>(), asked)
    }

    @Test fun aSharedAddressIsNotPaidByAWalletLinkedAfterTheTap() = runBlocking<Unit> {
        val prefs = FakePrefs()
        fun card() = PayReviewViewModel(
            mockk(relaxed = true) { every { getSharedPreferences(any(), any()) } returns prefs },
            nwc, mockk(relaxed = true), store, mockk(relaxed = true),
        )
        val share = mockk<ShareIntent>(relaxed = true) { every { id } returns "share"; every { account } returns null }
        val target = mockk<PayShareTarget>(relaxed = true)
        fun PayReviewViewModel.pay() = payLnurl(share, target, address, "example.com", 21_000, "", zap = false)
        suspend fun PayReviewViewModel.ended() = withTimeout(10_000) { busy.first { !it } }

        whileFetching(linked("other"))
        val card = card()
        card.pay()
        card.ended()
        assertEquals(NWCWalletChangedException.WORDS, card.error.value)
        assertEquals("nothing went out, so Pay may be tapped again", null, card.attempt(share))
        assertEquals(emptyList<String>(), asked)

        whileFetching(config.value)
        val twin = card()
        card.pay()
        twin.pay()
        card.ended()
        twin.ended()
        assertEquals("two cards of one share pay once", listOf("other"), asked)
    }

    @Test fun theWalletPagePaysAnAddressFromTheWalletAtTheTap() = runBlocking<Unit> {
        val pills = mockk<NotificationManager>(relaxed = true)
        val paying = spyk(nwc)
        val payments = WalletPayments(paying, pills, FakePrefs(), scope)
        val page = WalletViewModel(
            store, nwc, mockk(relaxed = true), mockk(relaxed = true), mockk(relaxed = true),
            mockk(relaxed = true) { every { state } returns MutableStateFlow(WalletState()) }, payments,
        )
        whileFetching(linked("other"))
        var cleared = 0
        page.payLnurl(address, 21_000, "bob@example.com", "", warned = false) { cleared++ }
        withTimeout(10_000) { payments.paying.first { !it } }
        verify(timeout = 5_000) { pills.showError(NWCWalletChangedException.WORDS, any(), any()) }
        assertEquals(0, cleared)
        assertEquals("no warning about it later", emptyList<WalletPayments.Unclear>(), payments.current())
        coVerify(exactly = 0) { paying.payInvoice(any(), any(), any(), any()) }
        page.viewModelScope.cancel()
    }
}
