package com.nostrvault.ui.screens

import com.nostrvault.service.MempoolApiService
import com.nostrvault.service.NostrService
import io.mockk.coEvery
import io.mockk.coVerify
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Before
import org.junit.Test

/** The sweep page says when the balance or the fee rates couldn't be loaded, asks again on a tap, and never guesses a fee. */
@OptIn(ExperimentalCoroutinesApi::class)
class BitcoinSweepLookupTest {
    private val rates = """{"fastestFee":31,"halfHourFee":22,"hourFee":12,"economyFee":3}"""
    private val failed = """{"error":"fetch fees: no such host"}"""
    private val nostr = mockk<NostrService>(relaxed = true) { every { ownerHexPubkey } returns "a".repeat(64) }
    @Volatile private var fees: String? = rates
    private val mempool = mockk<MempoolApiService>()

    @Before fun setUp() {
        Dispatchers.setMain(Dispatchers.Unconfined)
        coEvery { mempool.fetchAddressFunds(any()) } returns MempoolApiService.AddressFunds(70_000, 2)
    }

    @After fun tearDown() {
        Dispatchers.resetMain()
    }

    private fun page() = BitcoinSweepViewModel(nostr, mempool, { "bc1p" }, { fees })

    @Test fun ratesComeFromTheAnswerOrNotAtAll() {
        assertEquals(SweepFeeEstimates(economy = 3, normal = 22, fast = 31), SweepFeeEstimates.parse(rates))
        assertEquals(listOf(3, 22, 31), SweepFeeTier.entries.map { SweepFeeEstimates.parse(rates)!!.rate(it) })
        for (bad in listOf(null, "", "null", "[]", failed, """{"fastestFee":31}""", rates.replace("22", "0"), rates.replace("22", "\"x\""))) {
            assertNull(bad, SweepFeeEstimates.parse(bad))
        }
    }

    @Test fun aFailedFeeLookupIsSaidAndAskedAgain() = runBlocking<Unit> {
        fees = failed
        val page = page()
        withTimeout(5_000) { page.lookupFailed.first { it } }
        assertNull("no guessed rate", page.feeEstimates.value)
        assertEquals(70_000L, page.balanceSats.value)
        fees = rates
        page.lookUp()
        assertEquals(22, withTimeout(5_000) { page.feeEstimates.first { it != null } }!!.normal)
        assertFalse(page.lookupFailed.value)
        coVerify(exactly = 1) { mempool.fetchAddressFunds(any()) }
    }

    @Test fun aFailedBalanceLookupIsSaidAndAskedAgain() = runBlocking<Unit> {
        coEvery { mempool.fetchAddressFunds(any()) } returns null
        val page = page()
        withTimeout(5_000) { page.lookupFailed.first { it } }
        val answer = CompletableDeferred<MempoolApiService.AddressFunds?>()
        coEvery { mempool.fetchAddressFunds(any()) } coAnswers { answer.await() }
        page.lookUp()
        assertFalse("loading again", page.lookupFailed.value)
        page.lookUp()
        answer.complete(MempoolApiService.AddressFunds(5_000, 3))
        assertEquals(5_000L, withTimeout(5_000) { page.balanceSats.first { it != null } })
        assertEquals(3, page.utxoCount.value)
        coVerify(exactly = 2) { mempool.fetchAddressFunds(any()) }
    }

    /** Leaving would end the page before the answer: back does nothing while it is sent. */
    @Test fun thePageStaysWhileItSends() {
        val screen = java.io.File("src/main/java/com/nostrvault/ui/screens/BitcoinSweepScreen.kt").readText()
        assertEquals(1, Regex("""BackHandler\(enabled = busy\)""").findAll(screen).count())
        assertEquals("only through the busy check", 1, Regex("""onBack\(\)""").findAll(screen.substringBefore("// ── Warning page 1")).count())
        assertFalse("onClick = onBack)" in screen.substringBefore("// ── Warning page 1"))
    }
}
