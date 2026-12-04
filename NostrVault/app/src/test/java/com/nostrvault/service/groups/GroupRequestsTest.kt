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
import kotlinx.coroutines.test.TestCoroutineScheduler
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * One-tap Join part 1 in the group engine: a preview reads a group without
 * signing in or publishing, and a closed group's request the relay took is
 * kept as "Requested" (only when the relay named its key) until an admin's
 * 9000 turns it into the group, or Cancel takes it back.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class GroupRequestsTest {
    private val me = "b".repeat(64)
    private val relayUrl = "wss://groups.example.com"
    private val ref = GroupRef(relayUrl, "closed1")
    private val scheduler = TestCoroutineScheduler()
    private val dispatcher = StandardTestDispatcher(scheduler)
    private val account = MutableStateFlow(me)
    private val relays = HashMap<String, MutableList<FakeGroupRelay>>()
    private val prefs = FakePrefs()
    private var nextId = 0
    private val relayKeyHex = "a".repeat(64)
    private var relayKey: String = relayKeyHex
    private lateinit var g: GroupService

    @Before fun setUp() {
        val config = mockk<ConfigStore>()
        every { config.activeAccountHexPubkey } returns account
        g = GroupService(prefs, config, null, dispatcher, dispatcher) { false }
        g.connect = { url -> FakeGroupRelay(url).also { relays.getOrPut(url) { mutableListOf() } += it } }
        g.verify = { true }
        g.readList = { emptyList() }
        g.fetchRelayKey = { relayKey }
        g.sending.canSignNow = { true }
        g.sending.signer = { kind, content, tags ->
            val id = (++nextId).toString().padStart(64, '0')
            GroupSending.Signed(GroupWireEvent.of(id, account.value, 1000, kind, tags, content), "[\"EVENT\",{\"id\":\"$id\",\"kind\":$kind}]")
        }
    }

    private fun relay() = relays.getValue(relayUrl).last()
    private fun id(n: Int) = n.toString().padStart(64, '0')
    private fun reqs() = relay().sent.filter { it.startsWith("[\"REQ\"") }
    private fun subOf(marker: String) = reqs().last { it.contains(marker) }.substringAfter("[\"REQ\",\"").substringBefore('"')
    private fun putUser(sub: String, n: Int) =
        """["EVENT","$sub",{"id":"${id(n)}","pubkey":"$relayKeyHex","created_at":1100,"kind":9000,"tags":[["h","closed1"],["p","$me"]],"content":"","sig":""}]"""

    @Test fun previewReadsMetadataOnlyAndNeverSignsIn() = runTest(scheduler) {
        g.start(); runCurrent()
        val release = g.preview(ref)
        runCurrent()
        assertTrue(reqs().any { it.contains("\"#d\":[\"closed1\"]") && it.contains("39000") })
        assertTrue("no chat REQ for a group we're not in", reqs().none { it.contains("\"#h\"") })
        assertFalse("a preview is never signed in to", GroupRelayKeys.current(me).contains(relayUrl))
        assertTrue("nothing published", relay().sent.none { it.startsWith("[\"EVENT\"") })
        // Another screen's apply() keeps it while it's open.
        g.apply(g.entries.value)
        assertTrue(relay().sent.none { it.startsWith("[\"CLOSE\"") })
        release()
        runCurrent()
        assertTrue("closed once the page goes", relay().sent.any { it.startsWith("[\"CLOSE\"") })
    }

    private suspend fun kotlinx.coroutines.test.TestScope.requestTaken(): GroupJoin.State {
        g.start(); runCurrent()
        val join = async { g.sending.join(ref, null) }
        runCurrent()
        relay().relay("""["OK","${id(1)}",true,""]""")
        runCurrent()
        advanceTimeBy(GroupJoin.DEADLINE_MS + 1)
        runCurrent()
        return join.await()
    }

    @Test fun takenButNotApprovedStaysRequestedThenAdminApprovalMakesItTheGroup() = runTest(scheduler) {
        assertEquals(GroupJoin.State.Requested, requestTaken())
        assertTrue(g.requests.isRequested(ref))
        assertTrue("no row yet", g.entries.value.isEmpty())
        assertTrue("its relay can still sign us in to watch", GroupRelayKeys.current(me).contains(relayUrl))
        relay().relay(putUser(subOf("\"#p\""), 50))
        runCurrent()
        assertFalse(g.requests.isRequested(ref))
        assertEquals(listOf(ref), g.entries.value.map { it.ref })
    }

    @Test fun aRelayThatGaveNoKeyCanNeverConfirmSoItStaysAFailure() = runTest(scheduler) {
        relayKey = ""
        val result = requestTaken()
        assertEquals(GroupJoin.State.Failed(GroupJoin.PENDING), result)
        assertFalse(g.requests.isRequested(ref))
    }

    @Test fun aRefusedRequestShowsTheRelaysReason() = runTest(scheduler) {
        g.start(); runCurrent()
        val join = async { g.sending.join(ref, null) }
        runCurrent()
        relay().relay("""["OK","${id(1)}",false,"restricted: Group is closed, you need an invite code"]""")
        runCurrent()
        val result = join.await()
        assertTrue(result is GroupJoin.State.Failed && result.reason.contains("invite code"))
        assertFalse(g.requests.isRequested(ref))
    }

    @Test fun requestsComeBackForTheirAccountAndWatchAgain() = runTest(scheduler) {
        requestTaken()
        account.value = "c".repeat(64); runCurrent()
        assertTrue(g.requests.list.value.isEmpty())
        account.value = me; runCurrent()
        assertTrue(g.requests.isRequested(ref))
        relay().relay(putUser(subOf("\"#p\""), 51))
        runCurrent()
        assertEquals(listOf(ref), g.entries.value.map { it.ref })
    }

    @Test fun cancelSendsA9022AndDropsTheRequestOnlyWhenTaken() = runTest(scheduler) {
        requestTaken()
        val refused = async { g.sending.cancelRequest(ref) }
        runCurrent()
        assertTrue(relay().sent.any { it.contains("\"kind\":9022") })
        relay().relay("""["OK","${id(2)}",false,"error: nope"]""")
        runCurrent()
        assertTrue(refused.await() is GroupSend.State.Failed)
        assertTrue("refused: kept", g.requests.isRequested(ref))
        val cancel = async { g.sending.cancelRequest(ref) }
        runCurrent()
        relay().relay("""["OK","${id(3)}",true,""]""")
        runCurrent()
        assertEquals(GroupSend.State.Sent, cancel.await())
        assertFalse(g.requests.isRequested(ref))
        assertTrue("no row, no leave left behind", g.entries.value.isEmpty() && g.store().leaveTags.isEmpty())
    }
}
