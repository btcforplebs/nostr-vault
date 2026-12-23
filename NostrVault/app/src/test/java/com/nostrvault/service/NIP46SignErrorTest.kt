package com.nostrvault.service

import com.nostrvault.data.model.PostingAccount
import com.nostrvault.fips.FipsSignerLink
import com.nostrvault.relay.AccountBunkerConfig
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/** meshign#33 + Meshign e5c1199a step 3 on Android: reasons, what is retried, one answer. */
class NIP46SignErrorTest {
    @After fun reset() { NIP46Service.disconnectForTest() }

    @Test fun bridgeReasonsMapLikeApple() {
        assertTrue(NIP46SignError.fromBridge("timeout") is NIP46SignError.Timeout)
        assertTrue(NIP46SignError.fromBridge("offline") is NIP46SignError.Offline)
        assertTrue(NIP46SignError.fromBridge("disconnected") is NIP46SignError.NotConnected)
        val refused = NIP46SignError.fromBridge("rejected:not now")
        assertTrue(refused is NIP46SignError.Rejected)
        assertEquals("Your signer declined the request: not now", refused.message)
        assertTrue(NIP46SignError.fromBridge("error:bad id") is NIP46SignError.SignerFailed)
        assertTrue(NIP46SignError.fromBridge("") is NIP46SignError.SignerFailed)
    }

    @Test fun onlyNoAnswerIsRetried() {
        assertTrue(NIP46SignError.meansNoAnswer(NIP46SignError.Timeout()))
        assertTrue(NIP46SignError.meansNoAnswer(NIP46SignError.Offline()))
        assertTrue(NIP46SignError.meansNoAnswer(NIP46SignError.NotConnected()))
        assertTrue(NIP46SignError.meansNoAnswer(NIP46SignError.NoAnswer(30)))
        assertFalse(NIP46SignError.meansNoAnswer(NIP46SignError.Rejected("no")))
        assertFalse(NIP46SignError.meansNoAnswer(NIP46SignError.Cancelled()))
        assertFalse(NIP46SignError.meansNoAnswer(NIP46SignError.SignerFailed("x")))
        assertFalse(NIP46SignError.meansNoAnswer(IllegalStateException("x")))
    }

    @Test fun windowMessageSaysMinutes() {
        assertTrue(NIP46SignError.NoAnswer(300).message!!.startsWith("Your signer didn't answer in 5 minutes, so nothing was sent."))
        assertTrue(NIP46SignError.NoAnswer(30).message!!.contains("30 seconds"))
    }

    @Test fun notPostedMessageKeepsTheNote() {
        assertEquals("Not Posted: You stopped waiting for your signer, so nothing was sent. Your note is still here and saved as a draft.",
            SignerPostFailure.message(NIP46SignError.Cancelled().message))
        assertEquals("Not Posted: Your signer didn't sign it. Your note is still here and saved as a draft.", SignerPostFailure.message("  "))
    }

    @Test fun aWrongAccountOrRefusedLinkIsAnAnswerAnUnreachedBunkerIsNot() {
        assertFalse(NIP46SignError.meansNoAnswer(connectFailure("This bunker signs as abcd…, not this account")))
        assertFalse(NIP46SignError.meansNoAnswer(connectFailure(FipsSignerLink.NEEDS_NEWER_BUILD)))
        assertTrue(NIP46SignError.meansNoAnswer(connectFailure("Could not reach the bunker")))
        assertTrue(NIP46SignError.meansNoAnswer(connectFailure(null)))
    }

    private class SignBridge(val answers: ArrayDeque<String?>, val reason: String) : NIP46Service.Bridge {
        var signs = 0
        override fun connect(clientSecretKey: String, bunkerUrl: String): String? = null
        override fun connectBackground(clientSecretKey: String, bunkerUrl: String): String? = null
        override fun activate(signerPubkey: String): String? = null
        override fun drop(signerPubkey: String) {}
        override fun ping(): Int = 0
        override fun signWith(signerPubkey: String, eventJson: String): String? = null
        override fun sign(eventJson: String): String? { signs++; return answers.removeFirstOrNull() }
        override fun lastError(): String = reason
    }

    @Test fun aPersonSignReturnsTheSignedEvent() = runBlocking {
        val fake = SignBridge(ArrayDeque(listOf("{\"id\":\"1\"}")), "")
        NIP46Service.bridge = fake
        assertEquals("{\"id\":\"1\"}", NIP46Service.signForPerson("{}"))
        assertEquals(1, fake.signs)
        assertFalse(NIP46SignRetries.retrying.value)
    }

    @Test fun aRefusalComesBackAtOnceWithTheSignersWords() = runBlocking {
        val fake = SignBridge(ArrayDeque(listOf(null)), "rejected:denied")
        NIP46Service.bridge = fake
        val error = runCatching { NIP46Service.signForPerson("{}") }.exceptionOrNull()
        assertTrue(error is NIP46SignError.Rejected)
        assertEquals(1, fake.signs)
    }

    @Test fun aFailedLogInIsNotSentAndSaysWhy() = runBlocking {
        val fake = SignBridge(ArrayDeque(), "")
        NIP46Service.bridge = fake
        val error = runCatching {
            NIP46Service.signForPerson("{}") { throw IllegalStateException("This bunker signs as abcd…, not this account") }
        }.exceptionOrNull()
        assertTrue(error is NIP46SignError.SignerFailed)
        assertEquals(0, fake.signs)
    }

    /** Two bunker accounts: the active session is [key]'s. */
    private class SessionBridge(private val key: String) : NIP46Service.Bridge {
        val asked = mutableListOf<String>()
        override fun connect(clientSecretKey: String, bunkerUrl: String): String = "user-$key"
        override fun connectBackground(clientSecretKey: String, bunkerUrl: String): String? = null
        override fun activate(signerPubkey: String): String? = null
        override fun drop(signerPubkey: String) {}
        override fun ping(): Int = 0
        override fun signWith(signerPubkey: String, eventJson: String): String { asked += signerPubkey; return "signed" }
        override fun sign(eventJson: String): String { asked += "active"; return "signed" }
    }

    @Test fun theSignGoesToTheAccountsOwnSignerOnly() = runBlocking {
        val mine = "a".repeat(64)
        val other = "b".repeat(64)
        val fake = SessionBridge(mine)
        NIP46Service.bridge = fake
        val cfg = AccountBunkerConfig(bunkerURI = "bunker://$mine?relay=wss://r", clientSecretKey = "k", signerPubkey = "")
        assertEquals("user-$mine", NIP46Service.connectForAccount(cfg, "user-$mine"))
        assertEquals("signed", NIP46Service.signForPerson("{}", signerKey = mine))
        assertEquals("by name, never whichever is active", listOf(mine), fake.asked)
        // The account changed under it: nothing reaches the signer now active.
        val error = runCatching { NIP46Service.signForPerson("{}", signerKey = other) }.exceptionOrNull()
        assertTrue(error is PostingAccount.AccountChangedException)
        assertEquals(listOf(mine), fake.asked)
    }

    /** A signer that answers only when [release] is counted down. */
    private class SlowBridge : NIP46Service.Bridge {
        val asked = CountDownLatch(1)
        val release = CountDownLatch(1)
        @Volatile var signs = 0
        override fun connect(clientSecretKey: String, bunkerUrl: String): String? = null
        override fun connectBackground(clientSecretKey: String, bunkerUrl: String): String? = null
        override fun activate(signerPubkey: String): String? = null
        override fun drop(signerPubkey: String) {}
        override fun ping(): Int = 0
        override fun signWith(signerPubkey: String, eventJson: String): String? = null
        override fun sign(eventJson: String): String { signs++; asked.countDown(); release.await(10, TimeUnit.SECONDS); return "signed" }
    }

    @Test fun aSwitchWhileTheFirstTryWaitsEndsItAtOnce() = runBlocking {
        val fake = SlowBridge()
        NIP46Service.bridge = fake
        try {
            val sign = async(Dispatchers.Default) { runCatching { NIP46Service.signForPerson("{}") } }
            assertTrue(fake.asked.await(5, TimeUnit.SECONDS))
            NIP46SignRetries.accountSwitched()
            // Before the signer has answered anything.
            val error = withTimeout(5_000) { sign.await() }.exceptionOrNull()
            assertTrue("$error", error is PostingAccount.AccountChangedException)
            assertFalse("a switch is not the person's Cancel", NIP46SignError.personSaidNo(error!!))
            assertEquals(1, fake.signs)
        } finally {
            fake.release.countDown()
            // The dropped try ends here, not in the next test.
            NIP46SignRetries.tryScope.coroutineContext[Job]!!.children.forEach { it.join() }
        }
    }

    @Test fun anAnswerThatLandsAfterTheSwitchIsNotAccepted() = runBlocking {
        val fake = SlowBridge()
        NIP46Service.bridge = fake
        val active = AtomicReference("a")
        val sign = async(Dispatchers.Default) { runCatching { NIP46Service.signForPerson("{}", sameAccount = { active.get() == "a" }) } }
        assertTrue(fake.asked.await(5, TimeUnit.SECONDS))
        active.set("b")
        fake.release.countDown()
        assertTrue(withTimeout(5_000) { sign.await() }.exceptionOrNull() is PostingAccount.AccountChangedException)
        // Already switched: the signer isn't asked at all.
        assertTrue(runCatching { NIP46Service.signForPerson("{}", sameAccount = { false }) }.exceptionOrNull() is PostingAccount.AccountChangedException)
        assertEquals(1, fake.signs)
    }

    @Test fun onlyCancelAndARefusalAreThePersonsNo() {
        assertTrue(NIP46SignError.personSaidNo(NIP46SignError.Cancelled()))
        assertTrue(NIP46SignError.personSaidNo(NIP46SignError.Rejected("no")))
        assertFalse(NIP46SignError.personSaidNo(NIP46SignError.NoAnswer(300)))
        assertFalse(NIP46SignError.personSaidNo(NIP46SignError.SignerFailed("x")))
        // A kept follow stops on it, and still retries every other failure.
        assertFalse(KeptFollow.retryAfter(FollowPublishFailure.SignerSaidNo))
        for (why in listOf(null, FollowPublishFailure.SignerDidNotSign, FollowPublishFailure.AllRefused, FollowPublishFailure.NoneAnswered)) {
            assertTrue("$why", KeptFollow.retryAfter(why))
        }
    }
}
