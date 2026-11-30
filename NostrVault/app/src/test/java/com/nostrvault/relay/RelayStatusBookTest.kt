package com.nostrvault.relay

import com.nostrvault.relay.RelayStatusBook.FeedLink
import com.nostrvault.relay.RelayStatusBook.Link
import com.nostrvault.relay.RelayStatusBook.SignIn
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class RelayStatusBookTest {
    private var now = 1_000L
    private val book = RelayStatusBook(clock = { now })
    private val url = "wss://relay.example.com/"

    @Test
    fun spellingsShareOneRelay() {
        book.dialing("wss://Relay.Example.com")
        book.opened(url, 120)
        assertEquals(1, book.snapshot().size)
        assertEquals(Link.ONLINE, book["WSS://relay.example.com"]!!.link)
    }

    @Test
    fun onlineWhileAnySocketIsOpen() {
        book.dialing(url); book.dialing(url)
        assertEquals(Link.CONNECTING, book[url]!!.link)
        book.opened(url, 120)
        now = 2_000
        book.opened(url, 80)
        val s = book[url]!!
        assertEquals(Link.ONLINE, s.link)
        assertEquals(2, s.openSockets)
        assertEquals(1_000L, s.connectedSinceMs)
        assertEquals(80L, s.speedMs)
        book.closed(url, null)
        assertEquals(Link.ONLINE, book[url]!!.link)
        book.closed(url, "timed out")
        val down = book[url]!!
        assertEquals(Link.OFFLINE, down.link)
        assertNull(down.connectedSinceMs)
        assertEquals("timed out", down.lastError)
        // One "Connected" for the relay, not one per socket.
        assertEquals(listOf("Connected · 120 ms", "Dropped: timed out"), down.log.map { it.text })
    }

    @Test
    fun failedDialKeepsTheErrorAndStaysConnectingWhileAnotherDials() {
        book.dialing(url); book.dialing(url)
        book.failed(url, "refused the connection (502)")
        assertEquals(Link.CONNECTING, book[url]!!.link)
        book.failed(url, "refused the connection (502)")
        val s = book[url]!!
        assertEquals(Link.OFFLINE, s.link)
        assertEquals("refused the connection (502)", s.lastError)
        assertEquals(1, s.log.size)
        assertEquals(2, s.log.single().repeats)
    }

    @Test
    fun droppedDialGoesBackOffline() {
        book.dialing(url)
        book.dialDropped(url)
        assertEquals(Link.OFFLINE, book[url]!!.link)
        book.closed(url, "x") // no open socket: nothing to close
        assertEquals(0, book[url]!!.openSockets)
    }

    @Test
    fun logKeepsTheLast100Lines() {
        repeat(150) { book.notice(url, word(it)) }
        val log = book[url]!!.log
        assertEquals(RelayStatusBook.LOG_LINES, log.size)
        assertEquals("Notice: ${word(50)}", log.first().text)
        assertEquals("Notice: ${word(149)}", log.last().text)
    }

    /** A different word for each n with no digits in it, so no two fold together. */
    private fun word(n: Int) = n.toString(26).map { if (it.isDigit()) "qrstuvwxyz"[it - '0'] else it }.joinToString("")

    @Test
    fun aRelayGoingRoundTheSameLinesKeepsOneEach() {
        repeat(40) { i ->
            book.dialing(url)
            book.opened(url, handshakeMs = 100L + i)
            book.closed(url, why = "timed out")
            book.dialing(url)
            book.failed(url, why = "connection refused")
        }
        val log = book[url]!!.log
        assertEquals(listOf(40, 40, 40), log.map { it.repeats })
        assertEquals(listOf("Connected · 139 ms", "Dropped: timed out", "Not answering: connection refused"), log.map { it.text })
    }

    @Test
    fun foldsOnlyRecentLinesAlikeButForNumbers() {
        var log = emptyList<RelayStatusBook.LogLine>()
        for (t in listOf("A", "B", "C", "D", "E", "F")) log = RelayStatusBook.addLogLine(log, t, 1L)
        assertEquals(7, RelayStatusBook.addLogLine(log, "A", 2L).size)
        val b = RelayStatusBook.addLogLine(log, "B", 2L)
        assertEquals(listOf("A", "C", "D", "E", "F", "B"), b.map { it.text })
        assertEquals(RelayStatusBook.LogLine(2L, "B", 2), b.last())
        assertEquals(2, RelayStatusBook.addLogLine(listOf(RelayStatusBook.LogLine(1L, "Closed: x")), "Closed: y", 2L).size)
    }

    @Test
    fun relayWordsAreLogged() {
        book.subscriptionClosed(url, "")
        book.subscriptionClosed(url, "blocked: rate limited")
        book.postRefused(url, "blocked: not on whitelist")
        assertEquals(
            listOf("Closed: blocked: rate limited", "Post refused: blocked: not on whitelist"),
            book[url]!!.log.map { it.text },
        )
    }

    @Test
    fun signInMovesAskedSignedInRefused() {
        book.signInAsked(url)
        book.signInAsked(url)
        assertEquals(SignIn.ASKED, book[url]!!.signIn)
        book.signedIn(url)
        assertEquals(SignIn.SIGNED_IN, book[url]!!.signIn)
        book.signInRefused(url, "AUTH refused: restricted")
        val s = book[url]!!
        assertEquals(SignIn.REFUSED, s.signIn)
        assertEquals("AUTH refused: restricted", s.signInDetail)
        assertEquals(listOf("Asked to sign in", "Signed in", "Sign-in refused: AUTH refused: restricted"), s.log.map { it.text })
    }

    @Test
    fun feedStatesMirrorTheFeed() {
        book.feedStates(mapOf("wss://a.example/" to FeedLink.CONNECTED, "wss://b.example" to FeedLink.RECONNECTING))
        assertEquals(FeedLink.CONNECTED, book["wss://a.example"]!!.feed)
        book.feedStates(mapOf("wss://b.example" to FeedLink.CONNECTED))
        assertEquals(FeedLink.NONE, book["wss://a.example"]!!.feed)
        assertEquals(FeedLink.CONNECTED, book["wss://b.example"]!!.feed)
    }

    @Test
    fun forgetsOldOfflineRelaysPastTheCap() {
        val small = RelayStatusBook(clock = { now }, maxRelays = 3)
        small.opened("wss://up.example", 10)
        for (i in 0 until 5) small.notice("wss://r$i.example", "hi")
        val keys = small.snapshot().keys
        assertEquals(3, keys.size)
        assertTrue("wss://up.example" in keys)
        assertTrue("wss://r4.example" in keys)
    }
}
