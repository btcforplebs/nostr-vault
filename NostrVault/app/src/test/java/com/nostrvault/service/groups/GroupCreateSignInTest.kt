package com.nostrvault.service.groups

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.groups.GroupAdminFrames
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.groups.GroupWireEvent
import com.nostrvault.service.RelayAuthResponder
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * Create a group with a bunker or Amber account: when the relay wants a
 * sign-in, the tap on Create asks the signer once and the 9007 goes out once
 * more ([GroupAdmin.signInFor] stands in for RelayAuthResponder.signInFor).
 * No other admin action asks.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class GroupCreateSignInTest {
    private val me = "b".repeat(64)
    private val relayUrl = "wss://groups.example.com"
    private val ref = GroupRef(relayUrl, "studygroup1")
    private val scheduler = kotlinx.coroutines.test.TestCoroutineScheduler()
    private val dispatcher = StandardTestDispatcher(scheduler)
    private val account = MutableStateFlow(me)
    private val relays = HashMap<String, MutableList<FakeGroupRelay>>()
    private var list: List<GroupWireEvent>? = null
    private var nextId = 0
    private val signed = mutableListOf<Int>()
    private lateinit var g: GroupService
    private val details = GroupAdminFrames.Details("Gang", "About us", "", closed = false)

    /** Each ask: (relay, event id), and the callback to answer it with. */
    private val asks = mutableListOf<Pair<String, String>>()
    private var answer: ((RelayAuthResponder.SignInFor) -> Unit)? = null
    private var asked = 0

    @Before fun setUp() {
        val config = mockk<ConfigStore>()
        every { config.activeAccountHexPubkey } returns account
        g = GroupService(FakePrefs(), config, null, dispatcher, dispatcher) { false }
        g.connect = { url -> FakeGroupRelay(url).also { relays.getOrPut(url) { mutableListOf() } += it } }
        g.verify = { true }
        g.readList = { list }
        g.fetchRelayKey = { "a".repeat(64) }
        g.now = { 1_000_000_000L + scheduler.currentTime }
        g.sending.canSignNow = { true }
        g.sending.signer = { kind, content, tags ->
            signed += kind
            val id = (++nextId).toString().padStart(64, '0')
            GroupSending.Signed(GroupWireEvent.of(id, account.value, g.now() / 1000, kind, tags, content), "[\"EVENT\",{\"id\":\"$id\"}]")
        }
        g.admin.signInFor = { url, id, done -> asks += url to id; answer = done; true }
    }

    private fun relay() = relays.getValue(relayUrl).last()
    private fun id(n: Int) = n.toString().padStart(64, '0')
    private fun ok(n: Int, accepted: Boolean = true, msg: String = "") = relay().relay("""["OK","${id(n)}",$accepted,"$msg"]""")
    private fun authRequired(n: Int) = ok(n, false, "auth-required: must authenticate before creating a group")

    private fun TestScope.startCreate() = run {
        g.start(); runCurrent()
        val result = async { g.admin.create(relayUrl, details, onAskingSigner = { asked++ }) }
        runCurrent()
        authRequired(1); runCurrent()
        result
    }

    @Test fun signerApprovesThenTheCreateIsSentAgainAndMade() = runTest(scheduler) {
        val result = startCreate()
        assertEquals(listOf(relayUrl to id(1)), asks)
        assertEquals("the screen shows the signer line", 1, asked)
        assertTrue("the socket stays open while the signer is asked", relay().disconnects == 0)
        advanceTimeBy(30_000); runCurrent()
        assertTrue("still waiting for the signer past the relay timer", !result.isCompleted)
        answer!!(RelayAuthResponder.SignInFor.Resent); runCurrent()
        ok(1); runCurrent()
        advanceTimeBy(1_000); runCurrent()
        ok(2); runCurrent()
        val made = result.await() as GroupAdmin.Created.Ok
        assertEquals(listOf(made.ref), g.entries.value.map { it.ref })
        assertEquals("one 9007, one 9002: the resend is the socket's, not a new event", listOf(9007, 9002), signed)
        assertEquals(1, asks.size)
    }

    @Test fun signerDeclinesKeepsNothingAndSaysSignInFirst() = runTest(scheduler) {
        val result = startCreate()
        answer!!(RelayAuthResponder.SignInFor.NotSigned); runCurrent()
        assertEquals(GroupAdmin.Created.Failed(GroupAdmin.SIGN_IN_FIRST), result.await())
        assertEquals("withdrawn so a late sign-in can't send it", listOf(id(1)), relay().forgotten)
        assertTrue(g.entries.value.isEmpty())
    }

    @Test fun signerNeverAnswersTimesOut() = runTest(scheduler) {
        val result = startCreate()
        advanceTimeBy(GroupAdmin.SIGN_IN_WAIT_MS + 1); runCurrent()
        assertEquals(GroupAdmin.Created.Failed(GroupAdmin.SIGN_IN_FIRST), result.await())
        assertEquals(listOf(id(1)), relay().forgotten)
        answer!!(RelayAuthResponder.SignInFor.Resent); runCurrent()
        assertEquals("a late answer changes nothing", listOf(9007), signed)
    }

    @Test fun relayRefusesAgainAfterSignInIsFinalNoSecondAsk() = runTest(scheduler) {
        val result = startCreate()
        answer!!(RelayAuthResponder.SignInFor.Resent); runCurrent()
        authRequired(1); runCurrent()
        assertEquals(GroupAdmin.Created.Failed("Must authenticate before creating a group"), result.await())
        assertEquals("one signer request per tap", 1, asks.size)
    }

    @Test fun relayTurnsTheSignInDown() = runTest(scheduler) {
        val result = startCreate()
        answer!!(RelayAuthResponder.SignInFor.Refused("refused: nope")); runCurrent()
        assertEquals(GroupAdmin.Created.Failed(GroupAdmin.SIGN_IN_REFUSED), result.await())
    }

    @Test fun nothingToAskFailsAtOnceAsBefore() = runTest(scheduler) {
        g.admin.signInFor = { _, _, _ -> false }
        val result = startCreate()
        assertEquals(GroupAdmin.Created.Failed("Must authenticate before creating a group"), result.await())
        assertEquals(0, asked)
    }

    @Test fun keyInVaultSignsInOnTheSocketAndNeverAsks() = runTest(scheduler) {
        g.start(); runCurrent()
        val result = async { g.admin.create(relayUrl, details) }
        runCurrent()
        relay().awaiting = setOf(id(1))
        authRequired(1); runCurrent()
        relay().awaiting = emptySet()
        ok(1); runCurrent(); advanceTimeBy(1_000); runCurrent(); ok(2); runCurrent()
        assertTrue(result.await() is GroupAdmin.Created.Ok)
        assertTrue(asks.isEmpty())
    }

    @Test fun otherAdminActionsNeverAsk() = runTest(scheduler) {
        list = listOf(GroupWireEvent.of("1".repeat(64), me, 100, 10009, listOf(listOf("group", "studygroup1", relayUrl, "Study")), ""))
        g.start(); runCurrent()
        val edit = async { g.admin.edit(ref, details) }
        runCurrent()
        authRequired(1); runCurrent()
        assertEquals("Must authenticate before creating a group", edit.await())
        val invite = async { g.admin.invite(ref) }
        runCurrent(); advanceTimeBy(1_000); runCurrent()
        authRequired(2); runCurrent()
        assertTrue(invite.await().isFailure)
        assertTrue(asks.isEmpty())
    }

    @Test fun tronScreenClosedWhileAskedThenApprovedMustNotCreate() = runTest(scheduler) {
        val result = startCreate()
        result.cancel(); runCurrent()
        answer!!(RelayAuthResponder.SignInFor.Resent); runCurrent()
        ok(1); runCurrent(); advanceTimeBy(1_000); runCurrent(); ok(2); runCurrent()
        println("TRONCANCEL signed=$signed forgotten=${relay().forgotten.size} groups=${g.entries.value.size}")
        assertTrue("no group after Cancel", g.entries.value.isEmpty())
    }

    @Test fun tronSwitchWhileAskedSendsNothing() = runTest(scheduler) {
        val result = startCreate()
        val old = relay()
        account.value = "c".repeat(64); runCurrent()
        assertTrue(result.await() is GroupAdmin.Created.Failed)
        answer!!(RelayAuthResponder.SignInFor.Resent); runCurrent()
        assertEquals(listOf(9007), signed)
        assertTrue("old socket closed", old.disconnects > 0)
        assertTrue(g.entries.value.isEmpty())
    }

    @Test fun cancelAfterTheResendLetsTheCreateFinish() = runTest(scheduler) {
        val result = startCreate()
        answer!!(RelayAuthResponder.SignInFor.Resent); runCurrent()
        result.cancel(); runCurrent()
        ok(1); runCurrent(); advanceTimeBy(1_000); runCurrent(); ok(2); runCurrent()
        assertEquals("the relay may have made it: 9002 and the row follow", listOf(9007, 9002), signed)
        assertEquals(1, g.entries.value.size)
    }

    @Test fun cancelWhileAskedWithdrawsTheCreate() = runTest(scheduler) {
        val result = startCreate()
        result.cancel(); runCurrent()
        assertEquals("withdrawn from the socket", listOf(id(1)), relay().forgotten)
        advanceTimeBy(GroupAdmin.SIGN_IN_WAIT_MS + 1); runCurrent()
        assertEquals(listOf(9007), signed)
        assertTrue(g.entries.value.isEmpty())
    }

    @Test fun cancelAfterSendBeforeTheRefusalNeverAsks() = runTest(scheduler) {
        g.start(); runCurrent()
        val result = async { g.admin.create(relayUrl, details, onAskingSigner = { asked++ }) }
        runCurrent()
        assertEquals(listOf(9007), signed)
        result.cancel(); runCurrent()
        authRequired(1); runCurrent()
        assertTrue("no signer ask", asks.isEmpty())
        assertEquals(0, asked)
        assertEquals("withdrawn: no resend", listOf(id(1)), relay().forgotten)
        advanceTimeBy(GroupAdmin.SIGN_IN_WAIT_MS + 1); runCurrent()
        assertEquals("no 9002", listOf(9007), signed)
        assertTrue("no group", g.entries.value.isEmpty())
    }

    @Test fun cancelAfterSendThenAcceptedStillFinishes() = runTest(scheduler) {
        g.start(); runCurrent()
        val result = async { g.admin.create(relayUrl, details) }
        runCurrent()
        result.cancel(); runCurrent()
        ok(1); runCurrent(); advanceTimeBy(1_000); runCurrent(); ok(2); runCurrent()
        assertEquals(listOf(9007, 9002), signed)
        assertEquals(1, g.entries.value.size)
    }
}
