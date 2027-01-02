package com.nostrvault.service

import com.nostrvault.relay.RelayBlocklist
import com.nostrvault.relay.RelayStatusBook
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * Create a group with a bunker or Amber account (RelayAuthResponder.signInFor):
 * the signer is asked once, only on the socket that refused the create, and
 * the create goes out once more after the relay accepts the sign-in. Nothing
 * else asks the signer.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class RelayAuthSignInForTest {
    private val relay = "wss://groups.example.com"
    private val create = """["EVENT",{"id":"c9007","kind":9007}]"""

    private class Policy : RelayAuthResponder.Policy {
        var silent = false
        var decline = false
        var hold = false
        val signedFor = mutableListOf<Pair<String, Boolean>>()
        override val account = "aa"
        override fun isOwnRelay(url: String) = RelayStatusBook.key(url) == "wss://groups.example.com"
        override fun signsSilently() = silent
        override suspend fun sign(url: String, challenge: String, account: String, silentOnly: Boolean): Pair<String, String>? {
            signedFor += challenge to silentOnly
            if (hold) kotlinx.coroutines.awaitCancellation()
            if (decline || (silentOnly && !silent)) return null
            return "auth${signedFor.size}" to """{"id":"auth${signedFor.size}","kind":22242}"""
        }
    }

    private class Socket(url: String) {
        val wire = mutableListOf<String>()
        private var self: RelayAuthLink? = null
        val link: RelayAuthLink = RelayAuthResponder.link(url) { wire += it; self?.sent(it); true }.also { self = it; it.newSocket() }
        fun send(text: String) { wire += text; link.sent(text) }
        fun relay(text: String) { RelayStatusRecorder.frame(link.url, text); link.receive(text) }
    }

    private lateinit var policy: Policy
    private val outcomes = mutableListOf<RelayAuthResponder.SignInFor>()

    @Before fun setUp() {
        RelayAuthResponder.resetForTests()
        RelayStatusRecorder.resetForTests()
        RelayAuthResponder.scope = CoroutineScope(UnconfinedTestDispatcher())
        policy = Policy()
        RelayAuthResponder.install(policy)
    }

    @After fun tearDown() {
        RelayAuthResponder.resetForTests()
        RelayStatusRecorder.resetForTests()
        RelayAuthResponder.scope = CoroutineScope(Dispatchers.IO)
        RelayBlocklist.source = { emptyList() }
    }

    /** Pyramid: AUTH and the refusal in the same breath. */
    private fun refusedCreate(s: Socket) {
        s.send(create)
        s.relay("""["AUTH","chal"]""")
        s.relay("""["OK","c9007",false,"auth-required: must authenticate before creating a group"]""")
    }

    private fun ask() = RelayAuthResponder.signInFor(relay, "c9007") { outcomes += it }

    @Test fun `bunker refusal alone never asks the signer`() {
        val s = Socket(relay)
        refusedCreate(s)
        assertTrue(policy.signedFor.isEmpty())
        assertFalse(s.link.awaitsRetry("c9007"))
    }

    @Test fun `approved sign-in resends the create once on that socket only`() {
        val feed = Socket(relay)
        feed.send("""["REQ","feed",{}]""")
        feed.relay("""["AUTH","other"]""")
        val s = Socket(relay)
        refusedCreate(s)
        assertTrue(ask())
        assertEquals("one prompt, not silent", listOf("chal" to false), policy.signedFor)
        assertEquals("""["AUTH",{"id":"auth1","kind":22242}]""", s.wire.last())
        assertTrue("the other socket to the relay is not signed in", feed.wire.none { it.startsWith("[\"AUTH\"") })
        s.relay("""["OK","auth1",true,""]""")
        assertEquals(create, s.wire.last())
        assertEquals("sent twice in all", 2, s.wire.count { it == create })
        assertEquals(listOf<RelayAuthResponder.SignInFor>(RelayAuthResponder.SignInFor.Resent), outcomes)
        assertFalse("one per tap: a second ask on the same event does nothing", ask())
    }

    @Test fun `declined sign-in says not signed and resends nothing`() {
        policy.decline = true
        val s = Socket(relay)
        refusedCreate(s)
        assertTrue(ask())
        assertEquals(listOf<RelayAuthResponder.SignInFor>(RelayAuthResponder.SignInFor.NotSigned), outcomes)
        assertEquals(1, s.wire.count { it == create })
        assertEquals(1, policy.signedFor.size)
    }

    @Test fun `relay turning the sign-in down is reported as refused`() {
        val s = Socket(relay)
        refusedCreate(s)
        assertTrue(ask())
        s.relay("""["OK","auth1",false,"restricted: not on the list"]""")
        assertTrue(outcomes.single() is RelayAuthResponder.SignInFor.Refused)
        assertEquals(1, s.wire.count { it == create })
    }

    @Test fun `challenge after the refusal signs when it comes`() {
        val s = Socket(relay)
        s.send(create)
        s.relay("""["OK","c9007",false,"auth-required: sign in"]""")
        assertTrue(ask())
        assertTrue(policy.signedFor.isEmpty())
        s.relay("""["AUTH","late"]""")
        assertEquals(listOf("late" to false), policy.signedFor)
        s.relay("""["OK","auth1",true,""]""")
        assertEquals(create, s.wire.last())
        assertEquals(listOf<RelayAuthResponder.SignInFor>(RelayAuthResponder.SignInFor.Resent), outcomes)
    }

    @Test fun `a socket that goes away while the signer is asked ends it as not signed`() {
        policy.hold = true
        val s = Socket(relay)
        refusedCreate(s)
        assertTrue(ask())
        s.link.newSocket()
        assertEquals(listOf<RelayAuthResponder.SignInFor>(RelayAuthResponder.SignInFor.NotSigned), outcomes)
    }

    @Test fun `key in the app, other relays, never-connect relays and unknown events are never asked`() {
        val s = Socket(relay)
        refusedCreate(s)
        assertFalse("nothing holds that event", RelayAuthResponder.signInFor(relay, "nope") { outcomes += it })
        assertFalse("not the group's relay", RelayAuthResponder.signInFor("wss://elsewhere.example.com", "c9007") { outcomes += it })
        RelayBlocklist.source = { listOf(relay) }
        assertFalse("never connect", ask())
        RelayBlocklist.source = { emptyList() }
        policy.silent = true
        assertFalse("a key in the app signs by itself", ask())
        assertTrue(policy.signedFor.isEmpty())
        assertTrue(outcomes.isEmpty())
    }

    @Test fun `TRON second tap after a decline asks again on the same socket`() {
        policy.decline = true
        val s = Socket(relay)
        refusedCreate(s)
        assertTrue(ask())
        s.link.forget("c9007")
        policy.decline = false
        s.send("""["EVENT",{"id":"c2","kind":9007}]""")
        s.relay("""["AUTH","chal"]""")
        s.relay("""["OK","c2",false,"auth-required: must authenticate before creating a group"]""")
        assertTrue("second tap must ask", RelayAuthResponder.signInFor(relay, "c2") { outcomes += it })
        assertEquals(2, policy.signedFor.size)
    }

    @Test fun `TRON a withdrawn create is not sent by a later approval`() {
        val s = Socket(relay)
        refusedCreate(s)
        assertTrue(ask())
        s.link.forget("c9007")
        s.relay("""["OK","auth1",true,""]""")
        assertEquals(1, s.wire.count { it == create })
    }
}
