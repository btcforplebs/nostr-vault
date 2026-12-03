package com.nostrvault.service.groups

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.groups.GroupJoin
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.groups.GroupSend
import com.nostrvault.data.model.groups.GroupWireEvent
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
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * The group engine against fake sockets (groups D2): connects at start, reads
 * by `#d` and `#h`, and every send, join and leave ends in a visible state; a
 * failed one is withdrawn from its socket so a later sign-in can't send it.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class GroupServiceTest {
    private val me = "b".repeat(64)
    private val relayUrl = "wss://groups.example.com"
    private val ref = GroupRef(relayUrl, "studygroup1")
    private val scheduler = kotlinx.coroutines.test.TestCoroutineScheduler()
    private val dispatcher = StandardTestDispatcher(scheduler)
    private val account = MutableStateFlow(me)
    private val relays = HashMap<String, MutableList<FakeGroupRelay>>()
    private var list: List<GroupWireEvent>? = null
    private var nextId = 0
    private var signs = true
    private lateinit var g: GroupService

    private fun list10009(vararg groups: List<String>) = GroupWireEvent.of(
        "1".repeat(64), me, 100, 10009, groups.toList(), "",
    )

    @Before fun setUp() {
        val config = mockk<ConfigStore>()
        every { config.activeAccountHexPubkey } returns account
        g = GroupService(FakePrefs(), config, null, dispatcher, dispatcher) { false }
        g.connect = { url -> FakeGroupRelay(url).also { relays.getOrPut(url) { mutableListOf() } += it } }
        g.verify = { true }
        g.readList = { list }
        g.sending.canSignNow = { true }
        g.sending.signer = { kind, content, tags ->
            if (!signs) null else {
                val id = (++nextId).toString().padStart(64, '0')
                GroupSending.Signed(GroupWireEvent.of(id, account.value, 1000, kind, tags, content), "[\"EVENT\",{\"id\":\"$id\"}]")
            }
        }
    }

    private fun relay() = relays.getValue(relayUrl).last()
    private fun id(n: Int) = n.toString().padStart(64, '0')

    private fun TestScope.startWithGroup() {
        list = listOf(list10009(listOf("group", "studygroup1", relayUrl, "Study")))
        g.start()
        runCurrent()
    }

    @Test fun startReadsListAndOpensDAndHSubscriptions() = runTest(scheduler) {
        startWithGroup()
        assertEquals(listOf(ref), g.entries.value.map { it.ref })
        val reqs = relay().sent.filter { it.startsWith("[\"REQ\"") }
        assertTrue(reqs.any { it.contains("\"#d\":[\"studygroup1\"]") && it.contains("39002") })
        assertTrue(reqs.any { it.contains("\"#h\":[\"studygroup1\"]") && it.contains("\"kinds\":[9]") })
        assertTrue(GroupRelayKeys.current(me).contains(relayUrl))
        assertTrue("another account's keys never count", GroupRelayKeys.current("c".repeat(64)).isEmpty())
    }

    @Test fun failedReadKeepsSavedRows() = runTest(scheduler) {
        startWithGroup()
        list = null
        g.refreshList()
        runCurrent()
        assertEquals(listOf(ref), g.entries.value.map { it.ref })
    }

    @Test fun sendSentOnOkAndShownInChat() = runTest(scheduler) {
        startWithGroup()
        val err = async { g.sending.send("hello", ref) }
        runCurrent()
        assertNull(err.await())
        relay().relay("""["OK","${id(1)}",true,""]""")
        runCurrent()
        assertTrue(g.outgoing.value.isEmpty())
        assertEquals(listOf("hello"), g.states.value.getValue(ref).messages.map { it.content })
    }

    @Test fun authRequiredWithNobodyResendingFailsAndIsWithdrawn() = runTest(scheduler) {
        startWithGroup()
        async { g.sending.send("hello", ref) }
        runCurrent()
        relay().relay("""["OK","${id(1)}",false,"auth-required: sign in"]""")
        runCurrent()
        assertEquals(GroupSend.State.Failed("Sign in"), g.outgoing.value.getValue(id(1)).state)
        assertEquals(listOf(id(1)), relay().forgotten)
    }

    @Test fun authRequiredWhileSigningWaitsThenDeadlineFailsAndWithdraws() = runTest(scheduler) {
        startWithGroup()
        relay().awaiting = setOf(id(1))
        async { g.sending.send("hello", ref) }
        runCurrent()
        relay().relay("""["OK","${id(1)}",false,"auth-required: sign in"]""")
        runCurrent()
        assertEquals(GroupSend.State.Sending, g.outgoing.value.getValue(id(1)).state)
        advanceTimeBy(GroupSend.DEADLINE_MS + 1)
        runCurrent()
        assertEquals(GroupSend.State.Failed(GroupSend.TIMED_OUT), g.outgoing.value.getValue(id(1)).state)
        assertEquals(listOf(id(1)), relay().forgotten)
    }

    @Test fun refusedJoinIsNotSavedAndIsWithdrawn() = runTest(scheduler) {
        g.start(); runCurrent()
        val join = async { g.sending.join(ref, "code1") }
        runCurrent()
        assertTrue(relay().sent.any { it.contains(id(1)) })
        relay().relay("""["OK","${id(1)}",false,"restricted: invite code required"]""")
        runCurrent()
        assertEquals(GroupJoin.State.Failed("Invite code required"), join.await())
        assertTrue(g.entries.value.isEmpty())
        assertEquals(listOf(id(1)), relay().forgotten)
        assertFalse("the join's relay is no longer signed in to", GroupRelayKeys.current(me).contains(relayUrl))
    }

    @Test fun joinNeedsOkAndMembershipThenRowShows() = runTest(scheduler) {
        g.start(); runCurrent()
        val join = async { g.sending.join(ref, null) }
        runCurrent()
        assertTrue("sign-in allowed while joining", GroupRelayKeys.current(me).contains(relayUrl))
        relay().relay("""["OK","${id(1)}",true,""]""")
        runCurrent()
        val watch = relay().sent.first { it.contains("\"#p\"") }.substringAfter("[\"REQ\",\"").substringBefore('"')
        relay().relay("""["EVENT","$watch",{"id":"${"9".repeat(64)}","pubkey":"${"c".repeat(64)}","created_at":1,"kind":9000,"tags":[["h","studygroup1"],["p","$me"]],"content":"","sig":""}]""")
        runCurrent()
        assertEquals(GroupJoin.State.Joined, join.await())
        assertEquals(listOf(ref), g.entries.value.map { it.ref })
        assertTrue(relay().forgotten.isEmpty())
    }

    @Test fun leaveTimeoutKeepsRowAndIsWithdrawn() = runTest(scheduler) {
        startWithGroup()
        val leave = async { g.sending.leave(ref) }
        advanceTimeBy(GroupSend.DEADLINE_MS + 1)
        runCurrent()
        assertEquals(GroupSend.State.Failed(GroupSend.TIMED_OUT), leave.await())
        assertEquals(listOf(ref), g.entries.value.map { it.ref })
        assertEquals(listOf(id(1)), relay().forgotten)
    }

    @Test fun acceptedLeaveRemovesRow() = runTest(scheduler) {
        startWithGroup()
        val leave = async { g.sending.leave(ref) }
        runCurrent()
        relay().relay("""["OK","${id(1)}",true,""]""")
        runCurrent()
        assertEquals(GroupSend.State.Sent, leave.await())
        assertTrue(g.entries.value.isEmpty())
    }

    @Test fun accountSwitchEndsJoinAndClosesSockets() = runTest(scheduler) {
        g.start(); runCurrent()
        val join = async { g.sending.join(ref, null) }
        runCurrent()
        val old = relay()
        account.value = "c".repeat(64)
        runCurrent()
        assertEquals(GroupJoin.State.Failed(GroupService.ACCOUNT_CHANGED), join.await())
        assertTrue(old.disconnects > 0)
    }

    @Test fun readOnlyAccountCannotSendOrJoin() = runTest(scheduler) {
        startWithGroup()
        g.sending.canSignNow = { false }
        assertEquals(GroupSending.READ_ONLY, g.sending.send("hi", ref))
        assertEquals(GroupJoin.State.Failed(GroupSending.READ_ONLY), g.sending.join(ref, null))
    }

    @Test fun closedAuthRequiredShowsSignInProblemUnlessResending() = runTest(scheduler) {
        startWithGroup()
        val content = relay().sent.first { it.contains("\"#h\"") }.substringAfter("[\"REQ\",\"").substringBefore('"')
        relay().relay("""["CLOSED","$content","auth-required: private"]""")
        runCurrent()
        assertEquals(GroupService.asksToSignIn(ref), g.states.value.getValue(ref).problem)
    }

    @Test fun reconnectResendsSubscriptionsOnTheSameSocket() = runTest(scheduler) {
        startWithGroup()
        val r = relay()
        val before = r.sent.count { it.startsWith("[\"REQ\"") }
        r.connectionState.value = com.nostrvault.data.remote.WebSocketClient.ConnectionState.DISCONNECTED
        runCurrent()
        g.start(); runCurrent()
        assertEquals("no second socket", 1, relays.getValue(relayUrl).size)
        assertEquals(before * 2, r.sent.count { it.startsWith("[\"REQ\"") })
    }
}
