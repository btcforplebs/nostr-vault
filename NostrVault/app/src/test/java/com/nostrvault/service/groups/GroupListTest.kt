package com.nostrvault.service.groups

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.groups.GroupList10009
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.groups.GroupWireEvent
import com.nostrvault.service.ListMerge
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestCoroutineScheduler
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * The kind 10009 write (groups D4): only on a list read fresh, one `group` tag
 * per change, everything else kept, nothing written when the read fails
 * (Tron, #2940).
 */
@OptIn(ExperimentalCoroutinesApi::class)
class GroupListTest {
    private val me = "b".repeat(64)
    private val relayUrl = "wss://groups.example.com"
    private val ref = GroupRef(relayUrl, "studygroup1")
    private val other = GroupRef("wss://other.example.com", "x1")
    private val scheduler = TestCoroutineScheduler()
    private val dispatcher = StandardTestDispatcher(scheduler)
    private val account = MutableStateFlow(me)
    private var base: GroupList.Base = GroupList.Base.None
    private val signed = mutableListOf<Triple<List<List<String>>, String, Long>>()
    private val posted = mutableListOf<GroupWireEvent>()
    private var lookups = 0
    private lateinit var g: GroupService

    private fun list(createdAt: Long, tags: List<List<String>>, content: String = "") =
        GroupWireEvent.of(createdAt.toString().padStart(64, '1'), me, createdAt, 10009, tags, content)

    /** Most tests are about open groups whose details are in. */
    @Before fun setUp() {
        build()
        g.list.secret = { false }
    }

    private fun build() {
        val config = mockk<ConfigStore>()
        every { config.activeAccountHexPubkey } returns account
        g = GroupService(FakePrefs(), config, null, dispatcher, dispatcher) { false }
        g.connect = { url -> FakeGroupRelay(url) }
        g.verify = { true }
        g.readList = { null }
        g.fetchRelayKey = { "a".repeat(64) }
        g.sending.canSignNow = { true }
        g.list.lookup = { lookups++; base }
        g.list.signer = { tags, content, notBefore ->
            signed += Triple(tags, content, notBefore)
            GroupWireEvent.of((900 + signed.size).toString().padStart(64, '0'), me, maxOf(notBefore, 5000), 10009, tags, content)
        }
        g.list.post = { posted += it }
        // Stand-in encryption: "sealed:" + the JSON text. "kept" is a sealed empty half.
        g.list.openPrivate = { _, c -> if (c == "kept") "[]" else c.removePrefix("sealed:").takeIf { c.startsWith("sealed:") } }
        g.list.sealPrivate = { _, text -> "sealed:$text" }
    }

    private fun TestScope.start() { g.start(); runCurrent() }

    private fun TestScope.joinHere(r: GroupRef, name: String? = null) {
        val store = g.store().joined(GroupList10009.Entry(r, name), false)
        g.save(store)
        g.apply(store.shown(false))
        g.listChanged(); runCurrent()
    }

    private fun TestScope.leaveHere(r: GroupRef) {
        g.save(g.store().left(r, false))
        g.listChanged(); runCurrent()
    }

    @Test fun failedReadWritesNothingAndKeepsTheJoin() = runTest(scheduler) {
        start()
        base = GroupList.Base.Unknown(ListMerge.NOT_ANSWERED)
        joinHere(ref, "Study")
        assertTrue(signed.isEmpty())
        assertTrue(posted.isEmpty())
        assertEquals(ListMerge.NOT_ANSWERED, g.list.lastRefusal)
        assertEquals(listOf(ref), g.entries.value.map { it.ref })
        assertEquals("the join waits for the next read", listOf(ref), g.store().joins(false).map { it.ref })
    }

    @Test fun joinAddsOneTagAndKeepsEverythingElse() = runTest(scheduler) {
        val theirs = listOf(
            listOf("group", "x1", "wss://other.example.com", "Theirs"),
            listOf("r", "wss://relay.example.com"),
            listOf("group", "fipsroom", "wss://abc.fips"),
        )
        base = GroupList.Base.Found(list(4000, theirs, "kept"))
        start()
        joinHere(ref, "Study")
        assertEquals(1, signed.size)
        val (tags, content, notBefore) = signed.single()
        assertEquals(theirs + listOf(listOf("group", "studygroup1", relayUrl, "Study")), tags)
        assertEquals("kept", content)
        assertEquals(4001, notBefore)
        assertEquals(1, posted.size)
        assertTrue("done once the list has it", g.store().joins(false).isEmpty())
        assertEquals(setOf(ref, other), g.entries.value.map { it.ref }.toSet())
    }

    @Test fun leaveRemovesOnlyThatGroup() = runTest(scheduler) {
        val tags = listOf(
            listOf("group", "studygroup1", "wss://groups.example.com/", "Study"),
            listOf("group", "x1", "wss://other.example.com"),
            listOf("group", "studygroup1", "wss://elsewhere.example.com"),
        )
        base = GroupList.Base.Found(list(4000, tags))
        start()
        leaveHere(ref)
        assertEquals("the same id on another relay is another group", listOf(tags[1], tags[2]), signed.single().first)
        assertTrue(g.store().leaves(false).isEmpty())
    }

    @Test fun nothingToChangeSignsNothing() = runTest(scheduler) {
        base = GroupList.Base.Found(list(4000, listOf(listOf("group", "studygroup1", relayUrl))))
        start()
        joinHere(ref)
        assertTrue(signed.isEmpty())
        assertTrue(g.store().joins(false).isEmpty())
    }

    @Test fun confirmedNoListStartsOne() = runTest(scheduler) {
        base = GroupList.Base.None
        start()
        joinHere(ref)
        assertEquals(listOf(listOf("group", "studygroup1", relayUrl)), signed.single().first)
        assertEquals("", signed.single().second)
    }

    @Test fun secondChangeEditsTheListTheFirstWrote() = runTest(scheduler) {
        // Relays still serve the old copy after the first write: the second edits ours, not theirs.
        base = GroupList.Base.Found(list(4000, emptyList()))
        start()
        joinHere(ref)
        joinHere(other)
        assertEquals(2, signed.size)
        assertEquals(
            listOf(listOf("group", "studygroup1", relayUrl), listOf("group", "x1", "wss://other.example.com")),
            signed[1].first,
        )
    }

    @Test fun readOnlyAccountNeverWrites() = runTest(scheduler) {
        g.sending.canSignNow = { false }
        start()
        joinHere(ref)
        assertEquals(0, lookups)
        assertTrue(signed.isEmpty())
    }

    @Test fun aSignedEventThatIsNotTheListAskedForIsNotPosted() = runTest(scheduler) {
        g.list.signer = { _, content, notBefore -> GroupWireEvent.of("9".repeat(64), me, notBefore, 10009, emptyList(), content) }
        start()
        joinHere(ref)
        assertTrue(posted.isEmpty())
        assertFalse(g.store().joins(false).isEmpty())
    }

    @Test fun listTagHelpers() {
        val tags = listOf(listOf("group", "studygroup1", "WSS://Groups.Example.com/"), listOf("r", "x"))
        assertTrue(GroupList10009.names(tags[0], ref))
        assertFalse(GroupList10009.names(tags[1], ref))
        assertEquals(tags, GroupList10009.adding(GroupList10009.Entry(ref, "Study"), tags))
        assertEquals(listOf(listOf("r", "x")), GroupList10009.removing(ref, tags))
        assertNull(GroupList10009.removing(other, tags).firstOrNull { it.getOrNull(1) == "x1" })
    }

    // ── Private and closed groups stay out of the public tags ──

    @Test fun aPrivateGroupJoinGoesInTheEncryptedHalfOnly() = runTest(scheduler) {
        g.list.secret = { it == ref }
        base = GroupList.Base.Found(list(4000, listOf(listOf("group", "x1", "wss://other.example.com"))))
        start()
        joinHere(ref, "Study")
        val (tags, content, _) = signed.single()
        assertEquals(listOf(listOf("group", "x1", "wss://other.example.com")), tags)
        assertEquals("""sealed:[["group","studygroup1","$relayUrl","Study"]]""", content)
        assertTrue(g.store().joins(false).isEmpty())
        assertEquals(setOf(ref, other), g.entries.value.map { it.ref }.toSet())
    }

    @Test fun aPrivateGroupListedPubliclyIsMovedToTheEncryptedHalf() = runTest(scheduler) {
        g.list.secret = { it == ref }
        base = GroupList.Base.Found(list(4000, listOf(listOf("group", "studygroup1", relayUrl, "Study"), listOf("r", "x"))))
        start()
        joinHere(other)
        val (tags, content, _) = signed.single()
        assertEquals(listOf(listOf("r", "x"), listOf("group", "x1", "wss://other.example.com")), tags)
        assertEquals("""sealed:[["group","studygroup1","$relayUrl","Study"]]""", content)
    }

    @Test fun leavingAPrivateGroupDropsItFromTheEncryptedHalf() = runTest(scheduler) {
        val ev = list(4000, emptyList(), """sealed:[["group","studygroup1","$relayUrl"],["group","x1","wss://other.example.com"]]""")
        base = GroupList.Base.Found(ev)
        g.readList = { listOf(ev) }
        start()
        assertEquals("the encrypted half's groups show", setOf(ref, other), g.entries.value.map { it.ref }.toSet())
        leaveHere(ref)
        assertEquals("""sealed:[["group","x1","wss://other.example.com"]]""", signed.single().second)
    }

    @Test fun anEncryptedHalfThatCantBeOpenedIsNeverOverwritten() = runTest(scheduler) {
        // Nothing, an error text and garbage are not an empty half.
        val theirs = listOf(listOf("group", "x1", "wss://other.example.com"))
        for (answer in listOf(null, "", " \n", "error: denied", """[["group","g","wss://r.example.com"],7]""")) {
            g.list.openPrivate = { _, _ -> answer }
            g.list.secret = { it == ref }
            base = GroupList.Base.Found(list(4000, theirs, "opaque"))
            start()
            joinHere(ref)
            assertTrue("$answer: signed $signed", signed.isEmpty())
            assertEquals(GroupList.PRIVATE_UNREADABLE, g.list.lastRefusal)
            assertFalse("the join waits", g.store().joins(false).isEmpty())
        }
    }

    @Test fun publicJoinsAndLeavesStillGoOutWithTheEncryptedHalfAsItWas() = runTest(scheduler) {
        val hidden = GroupRef("wss://secret.example.com", "s1")
        val open = GroupRef("wss://open.example.com", "o1")
        val before = list(4000, listOf(listOf("group", "x1", "wss://other.example.com"), listOf("r", "x")),
            """sealed:[["group","s1","wss://secret.example.com"]]""")
        g.readList = { listOf(before) }
        base = GroupList.Base.Found(before)
        start()
        assertEquals(setOf(other, hidden), g.entries.value.map { it.ref }.toSet())
        g.list.openPrivate = { _, _ -> "" }
        g.list.secret = { it == ref }
        g.save(g.store().joined(GroupList10009.Entry(open, null), false).joined(GroupList10009.Entry(ref, "Secret Name"), false).left(other, false))
        g.listChanged(); runCurrent()
        val (tags, content, _) = signed.single()
        assertEquals(listOf(listOf("r", "x"), listOf("group", "o1", "wss://open.example.com")), tags)
        assertEquals(before.content, content)
        assertEquals("the private join waits", listOf(ref), g.store().joins(false).map { it.ref })
        assertTrue("the leave is done", g.store().leaves(false).isEmpty())
        assertEquals("the private group's row stays", setOf(hidden, open, ref), g.entries.value.map { it.ref }.toSet())
    }

    @Test fun aBadEncryptAnswerWritesNothing() = runTest(scheduler) {
        g.list.secret = { it == ref }
        val held = """sealed:[["group","x1","wss://other.example.com"]]"""
        base = GroupList.Base.Found(list(4000, emptyList(), held))
        start()
        val answers = listOf<(String) -> String?>({ null }, { "" }, { "error: denied" }, { it }, { "sealed:[]" }, { "error?iv=denied" })
        for (answer in answers) {
            g.list.openPrivate = { _, c -> if (c.startsWith("[")) c else c.removePrefix("sealed:") }
            g.list.sealPrivate = { _, text -> answer(text) }
            joinHere(ref)
            assertTrue("signed $signed", signed.isEmpty())
            assertEquals(GroupList.PRIVATE_UNSEALED, g.list.lastRefusal)
        }
        assertFalse("the join waits", g.store().joins(false).isEmpty())
    }

    @Test fun aJoinWaitsUntilTheGroupsDetailsAreIn() = runTest(scheduler) {
        build() // the app's own answer to which groups are secret
        base = GroupList.Base.Found(list(4000, listOf(listOf("r", "x"))))
        start()
        joinHere(ref, "Secret Name")
        assertTrue("its name went public: $signed", signed.isEmpty())
        assertEquals("the row shows meanwhile", listOf(ref), g.entries.value.map { it.ref })
        g._states.value = mapOf(ref to GroupService.GroupState(info = closedInfo()))
        g.listChanged(); runCurrent()
        assertEquals(listOf(listOf("r", "x")), signed.single().first)
        assertEquals("""sealed:[["group","studygroup1","$relayUrl","Secret Name"]]""", signed.single().second)
        assertTrue(g.store().joins(false).isEmpty())
    }

    private fun closedInfo() = com.nostrvault.data.model.groups.GroupInfo.from(
        GroupWireEvent.of("7".repeat(64), "a".repeat(64), 1, 39000, listOf(listOf("d", "studygroup1"), listOf("name", "S"), listOf("private"), listOf("closed")), ""), ref,
    )!!
}
