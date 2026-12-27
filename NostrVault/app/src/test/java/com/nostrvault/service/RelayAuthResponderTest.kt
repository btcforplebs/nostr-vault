package com.nostrvault.service

import com.nostrvault.relay.HavenConfig
import com.nostrvault.relay.RelayStatusBook
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestCoroutineScheduler
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * NIP-42 sign-in on the feed and post sockets (Relays page plan D-O9):
 * own-list relays only, automatic only with a key in the app, one AUTH per
 * connection, refused frames sent again after the OK, result in the book.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class RelayAuthResponderTest {
    private val own = "wss://paid.example.com"
    private val other = "wss://purplepag.es"
    private val req = """["REQ","feed-following",{"kinds":[1]}]"""
    private val post = """["EVENT",{"id":"ev1","kind":1,"content":"hi"}]"""

    private class FakePolicy(var silent: Boolean = true, var account0: String = "aa") : RelayAuthResponder.Policy {
        var signs = true
        override fun canSign() = signs
        val signedFor = mutableListOf<Triple<String, String, Boolean>>()
        var refuse = false
        override val account: String get() = account0
        override fun isOwnRelay(url: String) = RelayStatusBook.key(url) == "wss://paid.example.com"
        override fun signsSilently() = silent
        override suspend fun sign(url: String, challenge: String, account: String, silentOnly: Boolean): Pair<String, String>? {
            signedFor += Triple(url, challenge, silentOnly)
            if (refuse) return null
            return "auth${signedFor.size}" to """{"id":"auth${signedFor.size}","kind":22242}"""
        }
    }

    private lateinit var policy: FakePolicy

    @Before fun setUp() {
        RelayAuthResponder.resetForTests()
        RelayStatusRecorder.resetForTests()
        RelayAuthResponder.scope = CoroutineScope(UnconfinedTestDispatcher())
        policy = FakePolicy()
        RelayAuthResponder.install(policy)
    }

    @After fun tearDown() {
        RelayAuthResponder.resetForTests()
        RelayStatusRecorder.resetForTests()
        RelayAuthResponder.scope = CoroutineScope(Dispatchers.IO)
    }

    private class Socket(url: String) {
        val wire = mutableListOf<String>()
        private var self: RelayAuthLink? = null
        val link: RelayAuthLink = RelayAuthResponder.link(url) { wire += it; self?.sent(it); true }.also { self = it }
        fun send(text: String) { wire += text; link.sent(text) }
        fun relay(text: String) {
            RelayStatusRecorder.frame(urlOf(), text)
            link.receive(text)
        }
        private fun urlOf() = link.url
    }

    private fun socket(url: String = own) = Socket(url).also { it.link.newSocket() }

    @Test
    fun `own relay with a key in the app signs in and resends the refused REQ`() {
        val s = socket()
        s.send(req)
        s.relay("""["AUTH","chal-1"]""")
        assertEquals(listOf(Triple(own, "chal-1", true)), policy.signedFor)
        assertEquals("""["AUTH",{"id":"auth1","kind":22242}]""", s.wire.last())
        s.relay("""["CLOSED","feed-following","auth-required: sign in first"]""")
        assertTrue("the feed REQ waits for the sign-in", s.link.awaitsRetry("feed-following"))
        s.relay("""["OK","auth1",true,""]""")
        assertEquals(req, s.wire.last())
        assertFalse(s.link.awaitsRetry("feed-following"))
        assertEquals(RelayStatusBook.SignIn.SIGNED_IN, RelayStatusRecorder.status(own)?.signIn)
    }

    @Test
    fun `a refused post waits and goes out again after the OK`() {
        val s = socket()
        s.send(post)
        s.relay("""["OK","ev1",false,"auth-required: paid members only"]""")
        assertTrue("refused before any challenge: the challenge is on its way", s.link.awaitsRetry("ev1"))
        s.relay("""["AUTH","c"]""")
        assertTrue(s.link.awaitsRetry("ev1"))
        s.relay("""["OK","auth1",true,""]""")
        assertEquals(post, s.wire.last())
    }

    @Test
    fun `Sign in now also starts the DM read's one signing read`() {
        policy.silent = false
        val asked = mutableListOf<String>()
        RelayAuthResponder.dmReadSignInNow = { url -> asked += url; true }
        assertTrue("no feed socket waits, but the DM read starts one", RelayAuthResponder.signInNow(own))
        assertEquals(listOf(own), asked)
        assertFalse("never for a relay outside your lists", RelayAuthResponder.signInNow(other))
        assertEquals(listOf(own), asked)
    }

    @Test
    fun `look-up and other relays are never signed in to`() {
        val s = socket(other)
        s.send(req)
        s.relay("""["AUTH","c"]""")
        s.relay("""["CLOSED","feed-following","auth-required: x"]""")
        assertTrue(policy.signedFor.isEmpty())
        assertFalse(s.link.awaitsRetry("feed-following"))
        assertFalse("Sign in now refuses a relay outside your lists", RelayAuthResponder.signInNow(other))
        assertTrue(policy.signedFor.isEmpty())
    }

    @Test
    fun `bunker account is not prompted but Sign in now asks once`() {
        policy.silent = false
        val s = socket()
        s.send(req)
        s.relay("""["AUTH","c"]""")
        s.relay("""["CLOSED","feed-following","auth-required: x"]""")
        assertTrue("no automatic prompt", policy.signedFor.isEmpty())
        assertFalse("the pool doesn't wait for a sign-in nobody started", s.link.awaitsRetry("feed-following"))
        assertEquals(RelayStatusBook.SignIn.ASKED, RelayStatusRecorder.status(own)?.signIn)

        assertTrue(RelayAuthResponder.signInNow(own))
        assertEquals(listOf(Triple(own, "c", false)), policy.signedFor)
        assertFalse("a second tap while signing does nothing", RelayAuthResponder.signInNow(own))
        s.relay("""["OK","auth1",true,""]""")
        assertEquals(req, s.wire.last())
        assertEquals(RelayStatusBook.SignIn.SIGNED_IN, RelayStatusRecorder.status(own)?.signIn)
    }

    @Test
    fun `refused AUTH is given up for the run and never retried`() {
        val s = socket()
        s.send(req)
        s.relay("""["AUTH","c"]""")
        s.relay("""["OK","auth1",false,"restricted: not a member"]""")
        val st = RelayStatusRecorder.status(own)
        assertEquals(RelayStatusBook.SignIn.REFUSED, st?.signIn)
        assertEquals("refused: restricted: not a member", st?.signInDetail)
        // Another challenge and refusal on this socket: nothing.
        s.relay("""["AUTH","c2"]""")
        s.relay("""["CLOSED","feed-following","auth-required: x"]""")
        assertEquals(1, policy.signedFor.size)
        // Next socket to the same relay this run: not signed automatically either.
        val again = socket()
        again.send(req)
        again.relay("""["AUTH","c3"]""")
        assertEquals(1, policy.signedFor.size)
        assertFalse("and Sign in now can't loop on a refusing socket", s.link.signInNow())
    }

    @Test
    fun `closed again after sign-in gives up instead of looping`() {
        val s = socket()
        s.send(req)
        s.relay("""["AUTH","c"]""")
        s.relay("""["OK","auth1",true,""]""")
        s.relay("""["CLOSED","feed-following","auth-required: still no"]""")
        assertEquals(RelayStatusBook.SignIn.REFUSED, RelayStatusRecorder.status(own)?.signIn)
        val sentReqs = s.wire.count { it == req }
        s.relay("""["CLOSED","feed-following","auth-required: still no"]""")
        assertEquals(sentReqs, s.wire.count { it == req })
        assertEquals(1, policy.signedFor.size)
    }

    @Test
    fun `signer that won't sign is given up, and a new socket starts fresh only via Sign in now`() {
        policy.refuse = true
        val s = socket()
        s.relay("""["AUTH","c"]""")
        // Not signed is not a refusal: the relay still reads "Asks to sign in" (Sign in now).
        assertEquals(RelayStatusBook.SignIn.ASKED, RelayStatusRecorder.status(own)?.signIn)
        assertFalse(RelayAuthResponder.signsAutomatically(own))
        policy.refuse = false
        assertTrue("the user can still ask", RelayAuthResponder.signInNow(own))
        assertEquals(2, policy.signedFor.size)
    }

    @Test
    fun `Sign in now is offered to a bunker or Amber account on its own relays only`() {
        policy.silent = false
        assertTrue(RelayAuthResponder.canSignInNow(own))
        assertFalse("never for a look-up or follow's relay", RelayAuthResponder.canSignInNow(other))
        policy.signs = false
        assertFalse("a read-only npub can't sign", RelayAuthResponder.canSignInNow(own))
        policy.signs = true
        policy.account0 = ""
        assertFalse("no account", RelayAuthResponder.canSignInNow(own))
    }

    @Test
    fun `a key in the app gets Sign in now only after its signer didn't sign`() {
        assertFalse("signs by itself: no button", RelayAuthResponder.canSignInNow(own))
        policy.refuse = true
        socket().relay("""["AUTH","c"]""")
        assertTrue("declined this run: the button brings it back", RelayAuthResponder.canSignInNow(own))
        policy.refuse = false
        assertTrue(RelayAuthResponder.signInNow(own))
        assertFalse("the tap cleared the give-up", RelayAuthResponder.canSignInNow(own))
    }

    @Test
    fun `a signature for an older socket is not sent on the new one`() {
        var send: (() -> Unit)? = null
        val slow = object : RelayAuthResponder.Policy by policy {
            override suspend fun sign(url: String, challenge: String, account: String, silentOnly: Boolean): Pair<String, String>? {
                kotlinx.coroutines.suspendCancellableCoroutine<Unit> { c -> send = { c.resumeWith(Result.success(Unit)) } }
                return "x" to "{}"
            }
        }
        RelayAuthResponder.install(slow)
        val s = socket()
        s.relay("""["AUTH","c"]""")
        s.link.newSocket() // the socket dropped and redialled
        send!!()
        assertFalse(s.wire.any { it.startsWith("[\"AUTH\"") })
    }

    @Test
    fun `account switch mid-sign drops the signature`() {
        val s = socket()
        policy.account0 = "bb" // switched after this socket opened as aa
        s.relay("""["AUTH","c"]""")
        assertTrue(policy.signedFor.isEmpty())
        assertEquals(RelayStatusBook.SignIn.ASKED, RelayStatusRecorder.status(own)?.signIn)
    }

    @Test
    fun `a socket dialled for another account stays quiet and gives no one up`() {
        val s = socket() // dialled as aa
        policy.account0 = "bb"
        s.send(req)
        s.relay("""["AUTH","c"]""")
        s.relay("""["CLOSED","feed-following","auth-required: sign in"]""")
        assertTrue(policy.signedFor.isEmpty())
        assertTrue(s.wire.none { it.startsWith("[\"AUTH\"") })
        assertEquals(RelayStatusBook.SignIn.ASKED, RelayStatusRecorder.status(own)?.signIn)
        assertTrue("bb is not given up", RelayAuthResponder.signsAutomatically(own))
        policy.account0 = "aa"
        assertTrue("aa is not given up", RelayAuthResponder.signsAutomatically(own))
    }

    @Test
    fun `CLOSE forgets a REQ so it is not resent`() {
        val st = RelayAuthState()
        st.sent(req)
        st.receive(arr("""["CLOSED","feed-following","auth-required: x"]""")) { true }
        st.sent("""["CLOSE","feed-following"]""")
        assertEquals(RelayAuthState.Step.Sign("c"), st.receive(arr("""["AUTH","c"]""")) { true })
        st.authSent("a")
        assertEquals(RelayAuthState.Step.Resend(emptyList()), st.receive(arr("""["OK","a",true,""]""")) { true })
    }

    @Test
    fun `other refusals and other OKs are left alone`() {
        val st = RelayAuthState()
        st.sent(req)
        st.sent(post)
        var asked = 0
        assertEquals(RelayAuthState.Step.None, st.receive(arr("""["CLOSED","feed-following","rate-limited: slow down"]""")) { asked++; true })
        assertEquals(RelayAuthState.Step.None, st.receive(arr("""["OK","ev1",true,""]""")) { asked++; true })
        assertEquals(RelayAuthState.Step.None, st.receive(arr("""["OK","ev1",false,"blocked: spam"]""")) { asked++; true })
        assertEquals(RelayAuthState.Step.None, st.receive(arr("""["CLOSED","unknown","auth-required: x"]""")) { asked++; true })
        assertEquals("the lists and signer are not read for frames that need no sign-in", 0, asked)
    }

    @Test
    fun `remembers at most KEEP frames`() {
        val st = RelayAuthState(keep = 2)
        st.sent("""["REQ","a",{}]""")
        st.sent("""["REQ","b",{}]""")
        st.sent("""["REQ","c",{}]""")
        assertEquals(RelayAuthState.Step.None, st.receive(arr("""["CLOSED","a","auth-required: x"]""")) { true })
    }

    @Test
    fun `own lists are Your relays and Messages, not look-up relays`() {
        val cfg = HavenConfig(
            feedRelays = listOf("wss://read.example.com/"),
            blastrRelays = listOf("wss://write.example.com"),
            dmRelays = listOf("wss://DM.example.com"),
        )
        val keys = RelayAuthPolicy.ownRelayKeys(cfg)
        assertTrue("wss://read.example.com" in keys)
        assertTrue("wss://write.example.com" in keys)
        assertTrue("wss://dm.example.com" in keys)
        assertFalse("wss://purplepag.es" in keys)
        assertFalse("wss://user.kindpag.es" in keys)
    }

    /** Tron, #3211: the resent post's OK is a round trip away; the pool must keep waiting for it. */
    @Test
    fun `a resent post waits for its own OK after the sign-in`() {
        val s = socket()
        s.send(post)
        s.relay("""["OK","ev1",false,"auth-required: paid members only"]""")
        s.relay("""["AUTH","c"]""")
        s.relay("""["OK","auth1",true,""]""")
        assertEquals(post, s.wire.last())
        assertTrue("the resend's answer hasn't come", s.link.awaitsRetry("ev1"))
        s.relay("""["OK","ev1",true,""]""")
        assertFalse(s.link.awaitsRetry("ev1"))
    }

    /** Tron, #3211: a relay that refuses with auth-required but never sends AUTH. */
    @Test
    fun `no challenge in time settles the held refusals`() {
        val sched = TestCoroutineScheduler()
        RelayAuthResponder.scope = CoroutineScope(UnconfinedTestDispatcher(sched))
        val s = socket()
        val settled = mutableListOf<Boolean>()
        s.link.onSettled = { settled += it }
        s.send(post)
        s.relay("""["OK","ev1",false,"auth-required: paid members only"]""")
        assertTrue(s.link.awaitsRetry("ev1"))
        sched.advanceTimeBy(RelayAuthResponder.CHALLENGE_WAIT_MS + 1)
        sched.runCurrent()
        assertFalse(s.link.awaitsRetry("ev1"))
        assertEquals(listOf(false), settled)
        // A late challenge still signs in, but the given-up post is not sent behind the user's back.
        s.relay("""["AUTH","c"]""")
        s.relay("""["OK","auth1",true,""]""")
        assertEquals(1, s.wire.count { it == post })
    }

    /** Tron, #3211: an abort for an old socket must not release the new socket's held CLOSEDs. */
    @Test
    fun `a stale socket's aborted sign-in does not settle the new socket`() {
        val sched = TestCoroutineScheduler()
        RelayAuthResponder.scope = CoroutineScope(StandardTestDispatcher(sched))
        val s = socket()
        val settled = mutableListOf<Boolean>()
        s.link.onSettled = { settled += it }
        s.send(req)
        s.relay("""["AUTH","c"]""")
        s.link.newSocket()
        policy.account0 = "bb"
        sched.runCurrent()
        assertEquals(emptyList<Boolean>(), settled)
    }

    private fun arr(text: String) = Json.parseToJsonElement(text) as JsonArray

    @Test fun `ERROR auth-required signs in to an own relay, and to no other`() {
        for ((url, signs) in listOf(own to 1, other to 0)) {
            policy.signedFor.clear()
            val s = Socket(url)
            s.link.newSocket()
            s.send(req)
            s.relay("""["AUTH","c1"]""")
            s.relay("""["CLOSED","feed-following","ERROR: auth-required: sign in"]""")
            assertEquals(url, signs, policy.signedFor.size)
        }
    }

    @Test fun `sending a message signs in elsewhere only for the standard words`() {
        assertTrue(asksToSignIn(other, "auth-required: x") && asksToSignIn(own, "auth-required: x"))
        assertTrue(asksToSignIn(own, "ERROR: auth-required: x"))
        assertFalse(asksToSignIn(other, "ERROR: auth-required: x"))
        assertFalse(asksToSignIn(own, "blocked: x"))
    }
}
