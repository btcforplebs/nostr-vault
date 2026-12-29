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
import kotlinx.coroutines.launch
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
    private val relayKeyHex = "a".repeat(64)
    private var relayKey = kotlinx.coroutines.CompletableDeferred(relayKeyHex)
    private lateinit var g: GroupService

    private fun list10009(vararg groups: List<String>) = GroupWireEvent.of(
        "1".repeat(64), me, 100, 10009, groups.toList(), "",
    )

    private val prefs = FakePrefs()

    @Before fun setUp() { g = service() }

    private fun service(): GroupService {
        val config = mockk<ConfigStore>()
        every { config.activeAccountHexPubkey } returns account
        val g = GroupService(prefs, config, null, dispatcher, dispatcher) { false }
        g.connect = { url -> FakeGroupRelay(url).also { relays.getOrPut(url) { mutableListOf() } += it } }
        g.verify = { true }
        g.readList = { list }
        g.fetchRelayKey = { relayKey.await() }
        g.sending.canSignNow = { true }
        g.sending.signer = { kind, content, tags ->
            if (!signs) null else {
                val id = (++nextId).toString().padStart(64, '0')
                GroupSending.Signed(GroupWireEvent.of(id, account.value, 1000, kind, tags, content), "[\"EVENT\",{\"id\":\"$id\"}]")
            }
        }
        return g
    }

    private fun relay() = relays.getValue(relayUrl).last()
    private fun id(n: Int) = n.toString().padStart(64, '0')
    private fun subOf(r: FakeGroupRelay, marker: String) =
        r.sent.first { it.startsWith("[\"REQ\"") && it.contains(marker) }.substringAfter("[\"REQ\",\"").substringBefore('"')
    private fun eventFrame(sub: String, id: String, pubkey: String, kind: Int, tags: String, content: String = "") =
        """["EVENT","$sub",{"id":"$id","pubkey":"$pubkey","created_at":1,"kind":$kind,"tags":$tags,"content":"$content","sig":""}]"""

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

    @Test fun aHistoryBurstReachesTheChatInOneListNotOnePerMessage() = runTest(scheduler) {
        // A cold open brings hundreds of history frames at once: they reach Main
        // in one hop and the chat's list is published once, not copied per message.
        startWithGroup()
        val content = subOf(relay(), "\"kinds\":[9]")
        val sizes = mutableListOf<Int>()
        val watcher = launch(kotlinx.coroutines.test.UnconfinedTestDispatcher(scheduler)) {
            g.states.collect { sizes += it[ref]?.messages?.size ?: -1 }
        }
        for (n in 1..100) relay().relay(eventFrame(content, id(100 + n), "c".repeat(64), 9, """[["h","studygroup1"]]""", "m$n"))
        runCurrent()
        assertEquals(100, g.states.value[ref]?.messages?.size)
        assertEquals("one list for the burst", listOf(100), sizes.filter { it > 0 })
        watcher.cancel()
    }

    @Test fun reactionsInOneBatchFoldInOrderWithATakeBack() = runTest(scheduler) {
        // A history's reactions fold in one pass; a kind 5 later in the same batch still takes its own back.
        startWithGroup()
        val content = subOf(relay(), "\"kinds\":[9]")
        val alice = "c".repeat(64)
        val target = id(400)
        relay().relay(eventFrame(content, target, alice, 9, """[["h","studygroup1"]]""", "hi"))
        relay().relay(eventFrame(content, id(401), alice, 7, """[["h","studygroup1"],["e","$target"]]""", "+"))
        relay().relay(eventFrame(content, id(402), "d".repeat(64), 7, """[["h","studygroup1"],["e","$target"]]""", "+"))
        relay().relay(eventFrame(content, id(403), alice, 5, """[["h","studygroup1"],["e","${id(401)}"]]"""))
        relay().relay(eventFrame(content, id(404), alice, 7, """[["h","studygroup1"],["e","$target"]]""", "🔥"))
        runCurrent()
        assertEquals(listOf(id(402), id(404)), g.states.value[ref]?.reactions?.map { it.id })
    }

    @Test fun aClosedAfterAMessageInOneBatchKeepsItsProblem() = runTest(scheduler) {
        startWithGroup()
        val content = subOf(relay(), "\"kinds\":[9]")
        relay().relay(eventFrame(content, id(300), "c".repeat(64), 9, """[["h","studygroup1"]]""", "hi"))
        relay().relay("""["CLOSED","$content","restricted: members only"]""")
        runCurrent()
        assertEquals(1, g.states.value[ref]?.messages?.size)
        assertTrue("the CLOSED came after the message", g.states.value[ref]?.problem != null)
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

    @Test fun aMessageNotSentIsStillThereAfterARestart() = runTest(scheduler) {
        startWithGroup()
        val tags = com.nostrvault.data.model.groups.GroupReply.tags("f".repeat(64), "c".repeat(64), relayUrl, me)
        async { g.sending.send("refused", ref, extraTags = tags) }
        runCurrent()
        relay().relay("""["OK","${id(1)}",false,"blocked: slow down"]""")
        async { g.sending.send("still going", ref) }
        async { g.sending.send("sent", ref) }
        runCurrent()
        relay().relay("""["OK","${id(3)}",true,""]""")
        runCurrent()

        g = service()
        g.start(); runCurrent()
        assertEquals(setOf("refused", "still going"), g.outgoing.value.values.map { it.text }.toSet())
        assertEquals(GroupSend.State.Failed("Slow down"), g.outgoing.value.getValue(id(1)).state)
        assertEquals(tags, g.outgoing.value.getValue(id(1)).extraTags)
        assertEquals(GroupSend.State.Failed(GroupUnsentStore.INTERRUPTED), g.outgoing.value.getValue(id(2)).state)

        // Try again sends the very same event; Remove is for good.
        g.sending.retry(id(2)); runCurrent()
        assertTrue(relay().sent.any { it.contains(id(2)) })
        relay().relay("""["OK","${id(2)}",true,"duplicate: have it"]""")
        runCurrent()
        g.sending.discard(id(1))
        g = service()
        g.start(); runCurrent()
        assertTrue(g.outgoing.value.isEmpty())
    }

    @Test fun aMessageNotSentWaitsForItsOwnAccount() = runTest(scheduler) {
        startWithGroup()
        async { g.sending.send("hello", ref) }
        runCurrent()
        account.value = "c".repeat(64)
        runCurrent()
        assertTrue("not another account's", g.outgoing.value.isEmpty())
        account.value = me
        runCurrent()
        assertEquals(listOf("hello"), g.outgoing.value.values.map { it.text })
    }

    @Test fun sentReplyKeepsItsParentInTheChat() = runTest(scheduler) {
        startWithGroup()
        val parent = "f".repeat(64)
        val tags = com.nostrvault.data.model.groups.GroupReply.tags(parent, "c".repeat(64), relayUrl, me)
        async { g.sending.send("yes", ref, extraTags = tags) }
        runCurrent()
        assertEquals(parent, com.nostrvault.data.model.groups.GroupReply.parentId(g.outgoing.value.getValue(id(1)).extraTags))
        relay().relay("""["OK","${id(1)}",true,""]""")
        runCurrent()
        assertEquals(listOf(parent), g.states.value.getValue(ref).messages.map { it.replyTo })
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
        relay().relay("""["EVENT","$watch",{"id":"${"9".repeat(64)}","pubkey":"$relayKeyHex","created_at":1,"kind":9000,"tags":[["h","studygroup1"],["p","$me"]],"content":"","sig":""}]""")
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

    // ── Tron #2946 ──────────────────────────────────────────────────────

    @Test fun anotherRelayCannotAnswerOnThisRelaysSubscriptions() = runTest(scheduler) {
        val other = "wss://other.example.com"
        list = listOf(list10009(listOf("group", "studygroup1", relayUrl), listOf("group", "x1", other)))
        g.start(); runCurrent()
        val y = relays.getValue(relayUrl).last()
        val x = relays.getValue(other).last()
        val yContent = subOf(y, "\"#h\"")
        x.relay(eventFrame(yContent, id(50), "c".repeat(64), 9, """[["h","studygroup1"]]""", "spoof"))
        runCurrent()
        assertTrue("X's frame is not Y's chat", g.states.value.getValue(ref).messages.isEmpty())
        y.relay(eventFrame(yContent, id(51), "c".repeat(64), 9, """[["h","studygroup1"]]""", "real"))
        runCurrent()
        assertEquals(listOf("real"), g.states.value.getValue(ref).messages.map { it.content })
    }

    @Test fun anotherRelayCannotConfirmAJoin() = runTest(scheduler) {
        val other = "wss://other.example.com"
        list = listOf(list10009(listOf("group", "x1", other)))
        g.start(); runCurrent()
        val x = relays.getValue(other).last()
        val join = async { g.sending.join(ref, null) }
        runCurrent()
        val y = relays.getValue(relayUrl).last()
        y.relay("""["OK","${id(1)}",true,"pending approval"]""")
        runCurrent()
        val watch = subOf(y, "\"#p\"")
        x.relay(eventFrame(watch, id(60), relayKeyHex, 9000, """[["h","studygroup1"],["p","$me"]]"""))
        runCurrent()
        assertFalse("X can't add us to Y's group", join.isCompleted)
        assertTrue(g.entries.value.none { it.ref == ref })
    }

    @Test fun membershipFromAKeyThatIsNotTheRelaysDoesNotConfirm() = runTest(scheduler) {
        g.start(); runCurrent()
        val join = async { g.sending.join(ref, null) }
        runCurrent()
        relay().relay("""["OK","${id(1)}",true,""]""")
        runCurrent()
        val watch = subOf(relay(), "\"#p\"")
        relay().relay(eventFrame(watch, id(70), "c".repeat(64), 9000, """[["h","studygroup1"],["p","$me"]]"""))
        runCurrent()
        assertFalse(join.isCompleted)
        relay().relay(eventFrame(watch, id(71), relayKeyHex, 9000, """[["h","studygroup1"],["p","$me"]]"""))
        runCurrent()
        assertEquals(GroupJoin.State.Joined, join.await())
    }

    @Test fun metadataWaitsForTheRelaysKeyThenOnlyItsOwnCounts() = runTest(scheduler) {
        relayKey = kotlinx.coroutines.CompletableDeferred()
        startWithGroup()
        val meta = subOf(relay(), "\"#d\"")
        relay().relay(eventFrame(meta, id(80), "c".repeat(64), 39000, """[["d","studygroup1"],["name","Fake"]]"""))
        relay().relay(eventFrame(meta, id(81), relayKeyHex, 39000, """[["d","studygroup1"],["name","Real"]]"""))
        runCurrent()
        assertNull("held until the key is known", g.states.value.getValue(ref).info)
        relayKey.complete(relayKeyHex)
        runCurrent()
        assertEquals("Real", g.states.value.getValue(ref).info?.name)
    }

    @Test fun voiceRoomAndWhoIsLiveOnlyFromTheRelaysKey() = runTest(scheduler) {
        startWithGroup()
        runCurrent()
        val meta = subOf(relay(), "\"#d\"")
        val stranger = "c".repeat(64)
        relay().relay(eventFrame(meta, id(82), stranger, 39000, """[["d","studygroup1"],["livekit"]]"""))
        relay().relay(eventFrame(meta, id(83), stranger, 39004, """[["d","studygroup1"],["participant","$stranger"]]"""))
        runCurrent()
        assertNull(g.states.value.getValue(ref).voice)
        assertNull(g.states.value.getValue(ref).live)
        relay().relay(eventFrame(meta, id(84), relayKeyHex, 39000, """[["d","studygroup1"],["name","Run"],["livekit"]]"""))
        relay().relay(eventFrame(meta, id(85), relayKeyHex, 39004, """[["d","studygroup1"],["participant","$me"]]"""))
        runCurrent()
        assertEquals(true, g.states.value.getValue(ref).voice?.hasRoom)
        assertEquals(listOf(me), g.states.value.getValue(ref).live)
    }

    @Test fun cancelledJoinStillLeavesTheSignInList() = runTest(scheduler) {
        g.start(); runCurrent()
        val caller = launch { g.sending.join(ref, null) }
        runCurrent()
        assertTrue(GroupRelayKeys.current(me).contains(relayUrl))
        caller.cancel()
        runCurrent()
        relay().relay("""["OK","${id(1)}",false,"restricted: no"]""")
        runCurrent()
        assertFalse(GroupRelayKeys.current(me).contains(relayUrl))
        assertTrue("watch closed", relay().sent.any { it.startsWith("[\"CLOSE\"") })
    }

    @Test fun relayKeyFromNip11() {
        assertEquals("a".repeat(64), GroupRelayIdentity.keyOf("""{"self":"${"A".repeat(64)}","pubkey":"${"b".repeat(64)}"}"""))
        assertEquals("b".repeat(64), GroupRelayIdentity.keyOf("""{"pubkey":"${"b".repeat(64)}"}"""))
        assertNull(GroupRelayIdentity.keyOf("""{"pubkey":"npub1x"}"""))
        assertNull(GroupRelayIdentity.keyOf("not json"))
    }

    @Test fun unreachableKeyFetchIsAskedAgainOnReconnect() = runTest(scheduler) {
        var calls = 0
        var t = 0L
        g.now = { t }
        g.fetchRelayKey = { calls++; if (calls == 1) null else relayKeyHex }
        startWithGroup()
        val meta = subOf(relay(), "\"#d\"")
        relay().relay(eventFrame(meta, id(90), relayKeyHex, 39000, """[["d","studygroup1"],["name","Real"]]"""))
        runCurrent()
        assertNull(g.states.value.getValue(ref).info)
        t += 31_000
        relay().connectionState.value = com.nostrvault.data.remote.WebSocketClient.ConnectionState.DISCONNECTED
        runCurrent()
        relay().connectionState.value = com.nostrvault.data.remote.WebSocketClient.ConnectionState.CONNECTED
        runCurrent()
        assertEquals(2, calls)
        assertEquals("Real", g.states.value.getValue(ref).info?.name)
    }

    @Test fun nip11BodyIsCappedWhileReading() {
        var served = 0L
        val endless = object : java.io.InputStream() {
            override fun read(): Int { served++; return ' '.code }
            override fun read(b: ByteArray, off: Int, len: Int): Int { java.util.Arrays.fill(b, off, off + len, ' '.code.toByte()); served += len; return len }
        }
        assertNull(GroupRelayIdentity.readCapped(endless))
        assertTrue("stopped near 64 KB, read $served", served <= 64 * 1024 + 8 * 1024)
        assertEquals("{}", GroupRelayIdentity.readCapped("{}".byteInputStream()))
    }

    /** AN1 bug 2: both accounts are in the group, and the words were typed on the other one. */
    @Test fun aMessageWrittenOnAnotherAccountIsRefused() = runTest(scheduler) {
        startWithGroup()
        val err = async { g.sending.send("hello", ref, writtenAs = "c".repeat(64)) }
        runCurrent()
        assertEquals(GroupService.ACCOUNT_CHANGED, err.await())
        assertTrue(g.outgoing.value.isEmpty())
        assertTrue(relay().sent.none { it.startsWith("[\"EVENT\"") })
        val ok = async { g.sending.send("hello", ref, writtenAs = me) }
        runCurrent()
        assertNull(ok.await())
        assertEquals(1, g.outgoing.value.size)
    }
}
