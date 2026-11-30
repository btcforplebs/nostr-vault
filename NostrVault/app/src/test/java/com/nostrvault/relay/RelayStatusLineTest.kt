package com.nostrvault.relay

import com.nostrvault.relay.RelayStatusBook.Link
import com.nostrvault.relay.RelayStatusBook.SignIn
import com.nostrvault.relay.RelayStatusLine.Dot
import com.nostrvault.relay.RelayStatusLine.Probe
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The Relays page's dot and line per relay (plan D-O10 §3). */
class RelayStatusLineTest {
    private fun status(link: Link = Link.OFFLINE, speed: Long? = null, error: String? = null, signIn: SignIn = SignIn.NOT_ASKED) =
        RelayStatusBook.RelayStatus(key = "wss://r.x", url = "wss://r.x", link = link, speedMs = speed, lastError = error, signIn = signIn)

    @Test fun onlineWithSpeedFromProbe() {
        val l = RelayStatusLine.line(status(Link.ONLINE, speed = 90), Probe(ms = 120))
        assertEquals(Dot.GREEN, l.dot); assertEquals("Online · 120 ms", l.text); assertTrue(l.online)
    }

    @Test fun socketSpeedWhenNoProbe() {
        assertEquals("Online · 90 ms", RelayStatusLine.line(status(Link.ONLINE, speed = 90), null).text)
    }

    @Test fun slowOver500IsYellowAndStillOnline() {
        val l = RelayStatusLine.line(null, Probe(ms = 720))
        assertEquals(Dot.YELLOW, l.dot); assertEquals("Slow · 720 ms", l.text); assertTrue(l.online)
    }

    @Test fun notAnsweringIsRedWithReason() {
        val l = RelayStatusLine.line(null, Probe(why = "timed out"))
        assertEquals(Dot.RED, l.dot); assertEquals("Not answering · timed out", l.text); assertFalse(l.online)
        assertEquals("Not answering · refused", RelayStatusLine.line(status(error = "refused"), null).text)
    }

    @Test fun connectingIsYellow() {
        assertEquals(Dot.YELLOW, RelayStatusLine.line(status(Link.CONNECTING), null).dot)
        assertEquals("Connecting", RelayStatusLine.line(null, Probe(checking = true)).text)
    }

    @Test fun switchedOffGreysOnlyTheDot() {
        val l = RelayStatusLine.line(null, Probe(ms = 100), on = false)
        assertEquals(Dot.GREY, l.dot); assertEquals("Online · 100 ms", l.text)
    }

    @Test fun signInWordsAndBadge() {
        assertEquals("Asks to sign in", RelayStatusLine.line(status(Link.ONLINE, signIn = SignIn.ASKED), null).text)
        assertEquals("Sign-in refused", RelayStatusLine.line(status(Link.ONLINE, signIn = SignIn.REFUSED), null).text)
        val signed = RelayStatusLine.line(status(Link.ONLINE, speed = 50, signIn = SignIn.SIGNED_IN), null)
        assertTrue(signed.signedIn); assertEquals("Online · 50 ms", signed.text)
        assertEquals("Not asked", RelayStatusLine.signInText(null))
        assertEquals("Refused: paid only", RelayStatusLine.signInText(status(signIn = SignIn.REFUSED).copy(signInDetail = "paid only")))
    }

    @Test fun signInNowOnlyWhileAskedAndTheAppWontSignItself() {
        assertTrue(RelayStatusLine.showsSignInNow(status(signIn = SignIn.ASKED), canSignInNow = true))
        assertFalse("the app signs by itself", RelayStatusLine.showsSignInNow(status(signIn = SignIn.ASKED), canSignInNow = false))
        assertFalse(RelayStatusLine.showsSignInNow(status(signIn = SignIn.SIGNED_IN), canSignInNow = true))
        assertFalse("refused by the relay: a tap won't help", RelayStatusLine.showsSignInNow(status(signIn = SignIn.REFUSED), canSignInNow = true))
        assertFalse(RelayStatusLine.showsSignInNow(status(signIn = SignIn.NOT_ASKED), canSignInNow = true))
        assertFalse(RelayStatusLine.showsSignInNow(null, canSignInNow = true))
        assertEquals("Sign in now", RelayStatusLine.SIGN_IN_NOW)
    }

    @Test fun summaryCountsAndColours() {
        assertEquals("2 of 3 relays online" to Dot.YELLOW, RelayStatusLine.summary(mapOf("a" to true, "b" to true, "c" to false)))
        assertEquals("2 of 2 relays online" to Dot.GREEN, RelayStatusLine.summary(mapOf("a" to true, "b" to true)))
        assertEquals("0 of 1 relays online" to Dot.RED, RelayStatusLine.summary(mapOf("a" to false)))
        assertNull(RelayStatusLine.summary(emptyMap()))
    }

    @Test fun spellingsOfOneRelayMeetAndOnlineWins() {
        val slash = status(Link.ONLINE).copy(key = "wss://relay.primal.net/", url = "wss://relay.primal.net/", touchedMs = 1)
        val plain = status(Link.OFFLINE).copy(key = "wss://relay.primal.net", url = "wss://Relay.Primal.net", touchedMs = 9)
        val map = RelayStatusLine.byMatrixKey(listOf(slash, plain))
        assertEquals(1, map.size)
        assertEquals(Link.ONLINE, map[RelayMatrix.key("wss://relay.primal.net")]?.link)
    }

    @Test fun logNewestFirstWithRepeats() {
        val s = status().copy(log = listOf(RelayStatusBook.LogLine(1, "Connected"), RelayStatusBook.LogLine(2, "Notice: slow down", repeats = 3)))
        assertEquals(listOf("2 Notice: slow down (×3)", "1 Connected"), RelayStatusLine.logLines(s) { it.toString() })
    }
}
