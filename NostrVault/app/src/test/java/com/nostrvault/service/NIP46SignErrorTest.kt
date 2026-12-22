package com.nostrvault.service

import com.nostrvault.fips.FipsSignerLink
import com.nostrvault.relay.AccountBunkerConfig
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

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
        assertTrue(error is NIP46SignError.SignerFailed)
        assertEquals(listOf(mine), fake.asked)
    }
}
