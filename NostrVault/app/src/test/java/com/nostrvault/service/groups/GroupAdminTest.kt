package com.nostrvault.service.groups

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.groups.GroupAdminFrames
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
 * Making a group and the admin tools (GroupAdmin) against a fake relay: 9007
 * first and the 9002 only after its OK, the relay's refusal in its own words,
 * nothing saved on a refusal, and every refused or unanswered event withdrawn.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class GroupAdminTest {
    private val me = "b".repeat(64)
    private val relayUrl = "wss://groups.example.com"
    private val ref = GroupRef(relayUrl, "studygroup1")
    private val scheduler = kotlinx.coroutines.test.TestCoroutineScheduler()
    private val dispatcher = StandardTestDispatcher(scheduler)
    private val account = MutableStateFlow(me)
    private val relays = HashMap<String, MutableList<FakeGroupRelay>>()
    private var list: List<GroupWireEvent>? = null
    private var nextId = 0
    private val signed = mutableListOf<Pair<Int, List<List<String>>>>()
    private val relayKeyHex = "a".repeat(64)
    private lateinit var g: GroupService

    private val details = GroupAdminFrames.Details("Gang", "About us", "", closed = false)

    @Before fun setUp() {
        val config = mockk<ConfigStore>()
        every { config.activeAccountHexPubkey } returns account
        g = GroupService(FakePrefs(), config, null, dispatcher, dispatcher) { false }
        g.connect = { url -> FakeGroupRelay(url).also { relays.getOrPut(url) { mutableListOf() } += it } }
        g.verify = { true }
        g.readList = { list }
        g.fetchRelayKey = { relayKeyHex }
        g.now = { 1_000_000_000L + scheduler.currentTime }
        g.sending.canSignNow = { true }
        g.sending.signer = { kind, content, tags ->
            signed += kind to tags
            val id = (++nextId).toString().padStart(64, '0')
            GroupSending.Signed(GroupWireEvent.of(id, account.value, g.now() / 1000, kind, tags, content), "[\"EVENT\",{\"id\":\"$id\"}]")
        }
    }

    private fun relay() = relays.getValue(relayUrl).last()
    private fun id(n: Int) = n.toString().padStart(64, '0')
    private fun ok(n: Int, accepted: Boolean = true, msg: String = "") = relay().relay("""["OK","${id(n)}",$accepted,"$msg"]""")
    private fun subOf(marker: String) =
        relay().sent.first { it.startsWith("[\"REQ\"") && it.contains(marker) }.substringAfter("[\"REQ\",\"").substringBefore('"')
    private fun event(sub: String, id: String, pubkey: String, kind: Int, tags: String, at: Long = 1) =
        relay().relay("""["EVENT","$sub",{"id":"$id","pubkey":"$pubkey","created_at":$at,"kind":$kind,"tags":$tags,"content":"hi","sig":""}]""")

    private fun TestScope.startWithGroup(admin: Boolean = true) {
        list = listOf(GroupWireEvent.of("1".repeat(64), me, 100, 10009, listOf(listOf("group", "studygroup1", relayUrl, "Study")), ""))
        g.start()
        runCurrent()
        val meta = subOf("\"#d\"")
        val admins = if (admin) """[["d","studygroup1"],["p","$me","admin"]]""" else """[["d","studygroup1"]]"""
        event(meta, "e".repeat(64), relayKeyHex, 39001, admins)
        event(meta, "f".repeat(64), relayKeyHex, 39000,
            """[["d","studygroup1"],["name","Study"],["about","a"],["picture",""],["public"],["open"],["livekit"]]""")
        runCurrent()
    }

    @Test fun createSends9007ThenFull9002AfterItsOkThenAddsTheRow() = runTest(scheduler) {
        g.start(); runCurrent()
        val result = async { g.admin.create(relayUrl, details) }
        runCurrent()
        assertEquals("only the 9007 before its OK", listOf(9007), signed.map { it.first })
        val id = signed[0].second.single()[1]
        assertTrue(GroupRelayKeys.current(me).contains(relayUrl))
        ok(1)
        runCurrent()
        assertEquals("the 9002 waits for a later second than its 9007", listOf(9007), signed.map { it.first })
        advanceTimeBy(1_000); runCurrent()
        assertEquals(listOf(9007, 9002), signed.map { it.first })
        assertEquals(
            listOf(listOf("h", id), listOf("name", "Gang"), listOf("about", "About us"), listOf("picture", ""), listOf("open"), listOf("public")),
            signed[1].second,
        )
        ok(2)
        runCurrent()
        val made = result.await() as GroupAdmin.Created.Ok
        assertEquals(GroupRef(relayUrl, id), made.ref)
        assertNull(made.warning)
        assertEquals(listOf(made.ref), g.entries.value.map { it.ref })
        assertTrue(relay().forgotten.isEmpty())
    }

    @Test fun aGroupMadeInviteOnlyIsNeverListedPublicly() = runTest(scheduler) {
        val lists = mutableListOf<Pair<List<List<String>>, String>>()
        g.list.lookup = { GroupList.Base.None }
        g.list.openPrivate = { _, c -> c.removePrefix("sealed:") }
        g.list.sealPrivate = { _, text -> "sealed:$text" }
        g.list.signer = { tags, content, _ -> lists += tags to content; null }
        g.start(); runCurrent()
        val result = async { g.admin.create(relayUrl, details.copy(closed = true)) }
        runCurrent(); ok(1); advanceTimeBy(1_000); runCurrent(); ok(2); runCurrent()
        val made = result.await() as GroupAdmin.Created.Ok
        assertEquals("nothing in the public tags", listOf(emptyList<List<String>>()), lists.map { it.first }.distinct())
        assertTrue(lists.first().second.contains(made.ref.groupId))
    }

    @Test fun aJoinedPrivateGroupIsListedOnlyOnceItsDetailsCameInAndOnlyEncrypted() = runTest(scheduler) {
        val lists = mutableListOf<Pair<List<List<String>>, String>>()
        g.list.lookup = { GroupList.Base.None }
        g.list.openPrivate = { _, c -> c.removePrefix("sealed:") }
        g.list.sealPrivate = { _, text -> "sealed:$text" }
        g.list.signer = { tags, content, _ -> lists += tags to content; null }
        startWithGroup()
        val ref = GroupRef(relayUrl, "secret1")
        g.save(g.store().joined(com.nostrvault.data.model.groups.GroupList10009.Entry(ref, "Secret Name"), false))
        g.apply(g.store().shown(false))
        g.listChanged(); runCurrent()
        assertTrue("written before its details: $lists", lists.isEmpty())
        val meta = relay().sent.last { it.startsWith("[\"REQ\"") && it.contains("\"#d\"") && it.contains("secret1") }
            .substringAfter("[\"REQ\",\"").substringBefore('"')
        event(meta, "9".repeat(64), relayKeyHex, 39000, """[["d","secret1"],["name","S"],["private"],["closed"]]""")
        runCurrent()
        assertEquals(1, lists.size)
        assertTrue("no public tag names it", lists.single().first.none { "secret1" in it })
        assertTrue(lists.single().second.contains("secret1"))
    }

    @Test fun createRefusedShowsTheRelaysWordsAndSavesNothing() = runTest(scheduler) {
        g.start(); runCurrent()
        val result = async { g.admin.create(relayUrl, details) }
        runCurrent()
        ok(1, false, "restricted: only this relay's admins can create groups")
        runCurrent()
        assertEquals(GroupAdmin.Created.Failed("Only this relay's admins can create groups"), result.await())
        assertEquals("no 9002 after a refused 9007", listOf(9007), signed.map { it.first })
        assertTrue(g.entries.value.isEmpty())
        assertEquals(listOf(id(1)), relay().forgotten)
        assertFalse(GroupRelayKeys.current(me).contains(relayUrl))
    }

    @Test fun createWhoseDetailsAreRefusedStillAddsTheGroupWithAWarning() = runTest(scheduler) {
        g.start(); runCurrent()
        val result = async { g.admin.create(relayUrl, details) }
        runCurrent(); ok(1); advanceTimeBy(1_000); runCurrent()
        ok(2, false, "blocked: too long")
        runCurrent()
        val made = result.await() as GroupAdmin.Created.Ok
        assertEquals("Too long", made.warning)
        assertEquals(listOf(made.ref), g.entries.value.map { it.ref })
    }

    @Test fun createNeedsANameAndAWssRelay() = runTest(scheduler) {
        g.start(); runCurrent()
        assertEquals(GroupAdmin.Created.Failed(GroupAdmin.NEEDS_NAME), g.admin.create(relayUrl, details.copy(name = " ")))
        assertEquals(GroupAdmin.Created.Failed(GroupAdmin.BAD_RELAY), g.admin.create("ws://groups.example.com", details))
        assertTrue(signed.isEmpty())
    }

    @Test fun editIsAFullReplaceKeepingThe39000sOtherTags() = runTest(scheduler) {
        startWithGroup()
        val why = async { g.admin.setClosed(ref, true) }
        runCurrent()
        assertEquals(
            listOf(listOf("h", "studygroup1"), listOf("name", "Study"), listOf("about", "a"), listOf("picture", ""), listOf("closed"),
                listOf("public"), listOf("livekit")),
            signed.single().second,
        )
        ok(1); runCurrent()
        assertNull(why.await())
    }

    @Test fun removeSends9001AndShowsARefusal() = runTest(scheduler) {
        startWithGroup()
        val why = async { g.admin.remove(ref, "C".repeat(64)) }
        runCurrent()
        assertEquals(9001 to listOf(listOf("h", "studygroup1"), listOf("p", "c".repeat(64))), signed.single())
        ok(1, false, "blocked: insufficient permissions")
        runCurrent()
        assertEquals("Insufficient permissions", why.await())
        assertEquals(listOf(id(1)), relay().forgotten)
    }

    @Test fun deleteMessageLeavesTheChatOnceTheRelayTakesIt() = runTest(scheduler) {
        startWithGroup()
        val content = subOf("\"kinds\":[9]")
        event(content, "d".repeat(64), "c".repeat(64), 9, """[["h","studygroup1"]]""")
        runCurrent()
        assertEquals(1, g.states.value.getValue(ref).messages.size)
        val why = async { g.admin.deleteMessage(ref, "d".repeat(64)) }
        runCurrent()
        assertEquals(1, g.states.value.getValue(ref).messages.size)
        ok(1); runCurrent()
        assertNull(why.await())
        assertTrue(g.states.value.getValue(ref).messages.isEmpty())
    }

    @Test fun anAdminsDeleteRemovesTheMessageForMembersButAStrangersDoesNot() = runTest(scheduler) {
        startWithGroup()
        val content = subOf("\"kinds\":[9]")
        val reactions = subOf("9005")
        event(content, "d".repeat(64), "c".repeat(64), 9, """[["h","studygroup1"]]""")
        runCurrent()
        event(reactions, "7".repeat(64), "c".repeat(64), 9005, """[["h","studygroup1"],["e","${"d".repeat(64)}"]]""")
        runCurrent()
        assertEquals("a non-admin's 9005 changes nothing", 1, g.states.value.getValue(ref).messages.size)
        event(reactions, "8".repeat(64), me, 9005, """[["h","studygroup1"],["e","${"d".repeat(64)}"]]""")
        runCurrent()
        assertTrue(g.states.value.getValue(ref).messages.isEmpty())
    }

    @Test fun inviteReturnsTheCodeOnlyWhenTaken() = runTest(scheduler) {
        startWithGroup()
        val code = async { g.admin.invite(ref) }
        runCurrent()
        val (kind, tags) = signed.single()
        assertEquals(9009, kind)
        ok(1); runCurrent()
        assertEquals(tags[1][1], code.await().getOrThrow())

        val refused = async { g.admin.invite(ref) }
        advanceTimeBy(1_000); runCurrent()
        ok(2, false, "invalid moderation action: event kind 9009 is not a supported moderation action")
        runCurrent()
        assertEquals("Invalid moderation action: event kind 9009 is not a supported moderation action", refused.await().exceptionOrNull()?.message)
    }

    @Test fun deleteGroupDropsTheRowOnlyWhenTaken() = runTest(scheduler) {
        startWithGroup()
        val first = async { g.admin.deleteGroup(ref) }
        advanceTimeBy(GroupSend.DEADLINE_MS + 1); runCurrent()
        assertEquals(GroupSend.TIMED_OUT, first.await())
        assertEquals(listOf(ref), g.entries.value.map { it.ref })
        assertEquals(listOf(id(1)), relay().forgotten)

        val second = async { g.admin.deleteGroup(ref) }
        runCurrent()
        assertEquals(9008 to listOf(listOf("h", "studygroup1")), signed.last())
        ok(2); runCurrent()
        assertNull(second.await())
        assertTrue(g.entries.value.isEmpty())
    }

    @Test fun twoAdminEventsForOneGroupNeverShareASecond() = runTest(scheduler) {
        startWithGroup()
        val edit = async { g.admin.setClosed(ref, true) }
        runCurrent(); ok(1); runCurrent()
        assertNull(edit.await())
        val remove = async { g.admin.remove(ref, "c".repeat(64)) }
        runCurrent()
        assertEquals("waits for the next second", 1, signed.size)
        advanceTimeBy(1_000); runCurrent()
        assertEquals(2, signed.size)
        ok(2); runCurrent()
        assertNull(remove.await())
    }

    @Test fun aDuplicateCreateIsAFailureNotACreatedGroup() = runTest(scheduler) {
        g.start(); runCurrent()
        val result = async { g.admin.create(relayUrl, details) }
        runCurrent()
        ok(1, false, "duplicate: group already exists")
        runCurrent()
        assertEquals(GroupAdmin.Created.Failed("Group already exists"), result.await())
        assertEquals(listOf(9007), signed.map { it.first })
        assertTrue(g.entries.value.isEmpty())
    }

    @Test fun anOlder39000NeverReplacesANewerOne() = runTest(scheduler) {
        startWithGroup()
        val meta = subOf("\"#d\"")
        event(meta, "6".repeat(64), relayKeyHex, 39000, """[["d","studygroup1"],["name","New"],["public"],["closed"]]""", at = 50)
        runCurrent()
        event(meta, "5".repeat(64), relayKeyHex, 39000, """[["d","studygroup1"],["name","Stale"],["public"],["open"],["livekit"]]""", at = 40)
        runCurrent()
        val info = g.states.value.getValue(ref).info!!
        assertEquals("New", info.name)
        assertTrue(info.isClosed)
        assertEquals("the stale copy's tags don't reach the next 9002", listOf(listOf("public")), info.kept)
    }

    @Test fun aLive39000AfterEoseCountsEvenWithAnOlderStamp() = runTest(scheduler) {
        startWithGroup()
        val meta = subOf("\"#d\"")
        event(meta, "6".repeat(64), relayKeyHex, 39000, """[["d","studygroup1"],["name","Stored"],["public"],["open"]]""", at = 50)
        relay().relay("""["EOSE","$meta"]""")
        runCurrent()
        // Another admin's device with a slow clock edits: relay29 stamps the 39000 with that 9002's created_at.
        event(meta, "5".repeat(64), relayKeyHex, 39000, """[["d","studygroup1"],["name","Edited"],["public"],["closed"]]""", at = 45)
        runCurrent()
        assertEquals("Edited", g.states.value.getValue(ref).info!!.name)
    }

    @Test fun accountSwitchEndsAnAdminActionInProgress() = runTest(scheduler) {
        startWithGroup()
        val why = async { g.admin.remove(ref, "c".repeat(64)) }
        runCurrent()
        account.value = "c".repeat(64)
        runCurrent()
        assertEquals(GroupService.ACCOUNT_CHANGED, why.await())
    }
}
