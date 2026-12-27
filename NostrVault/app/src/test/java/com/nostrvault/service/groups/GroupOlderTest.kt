package com.nostrvault.service.groups

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.ChatOlder
import com.nostrvault.data.model.groups.GroupMessage
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.groups.GroupWireEvent
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** A group's older messages, a page at a time, until its relay says there are none. */
@OptIn(ExperimentalCoroutinesApi::class)
class GroupOlderTest {
    private val me = "b".repeat(64)
    private val bob = "c".repeat(64)
    private val url = "wss://groups.example.com"
    private val ref = GroupRef(url, "studygroup1")
    private val scheduler = kotlinx.coroutines.test.TestCoroutineScheduler()
    private val dispatcher = StandardTestDispatcher(scheduler)
    private lateinit var relay: FakeGroupRelay

    private val g: GroupService by lazy {
        val config = mockk<ConfigStore>()
        every { config.activeAccountHexPubkey } returns MutableStateFlow(me)
        GroupService(FakePrefs(), config, null, dispatcher, dispatcher) { false }.also { g ->
            g.connect = { u -> FakeGroupRelay(u).also { relay = it } }
            g.verify = { true }
            g.readList = { listOf(GroupWireEvent.of("1".repeat(64), me, 100, 10009, listOf(listOf("group", "studygroup1", url, "Study")), "")) }
            g.fetchRelayKey = { "a".repeat(64) }
        }
    }

    private fun reqs() = relay.sent.filter { it.startsWith("[\"REQ\"") }
    private fun sub(req: String) = req.substringAfter("[\"REQ\",\"").substringBefore('"')
    private fun message(sub: String, n: Int, at: Int = n) = relay.relay(
        """["EVENT","$sub",{"id":"${n.toString().padStart(64, '0')}","pubkey":"$bob","created_at":$at,"kind":9,"tags":[["h","studygroup1"]],"content":"m$n","sig":""}]""",
    )
    private fun shown() = g.states.value.getValue(ref).messages.map { it.content }
    private fun older() = g.older.states.value[ref]

    private fun TestScope.open(vararg newest: Int) {
        g.start(); runCurrent()
        val content = sub(reqs().first { "\"kinds\":[9]" in it })
        newest.forEach { message(content, it) }
        relay.relay("""["EOSE","$content"]""")
        runCurrent()
    }

    @Test fun `older pages go on top until the relay has no more, and ring no alert`() = runTest(scheduler) {
        open(101, 100)
        val rang = mutableListOf<GroupMessage>()
        val listener = launch(UnconfinedTestDispatcher(scheduler)) { g.arrivals.collect { rang += it.second } }
        g.older.load(ref); g.older.load(ref); runCurrent()
        assertEquals(ChatOlder.LOADING, older())
        val asked = reqs().filter { "\"until\":101" in it }
        assertEquals("asked once", 1, asked.size)
        message(sub(asked[0]), 100); message(sub(asked[0]), 51); message(sub(asked[0]), 50)
        relay.relay("""["EOSE","${sub(asked[0])}"]"""); runCurrent()
        assertEquals(listOf("m50", "m51", "m100", "m101"), shown())
        assertEquals(ChatOlder.MAYBE, older())
        assertTrue("closed when read", relay.sent.any { it == """["CLOSE","${sub(asked[0])}"]""" })
        assertTrue("their reactions too", reqs().any { "\"#e\"" in it && "0050\"" in it && "0051\"" in it })

        val from = reqs().size
        g.older.load(ref); runCurrent()
        // Only what is here already: it asks on by itself, and an empty page is the end.
        var at = from
        repeat(6) { at = answer(at, 50..51); advanceTimeBy(100); runCurrent() }
        assertEquals(ChatOlder.NONE, older())
        val before = reqs().size
        g.older.load(ref); runCurrent()
        assertEquals("nothing older: not asked again", before, reqs().size)
        assertTrue(rang.isEmpty())
        listener.cancel()
    }

    @Test fun `a silent or refusing relay can be asked again, and is not the end`() = runTest(scheduler) {
        open(100)
        g.older.load(ref); runCurrent()
        advanceTimeBy(13_000); runCurrent()
        assertEquals(ChatOlder.UNANSWERED, older())
        g.older.load(ref); runCurrent()
        assertEquals("scrolling doesn't hammer it", ChatOlder.UNANSWERED, older())

        g.older.retry(ref); runCurrent()
        relay.relay("""["CLOSED","${sub(reqs().last())}","error: slow down"]"""); runCurrent()
        assertEquals(ChatOlder.UNANSWERED, older())

        g.older.retry(ref); runCurrent()
        val req = reqs().last()
        message(sub(req), 7)
        relay.relay("""["EOSE","${sub(req)}"]"""); runCurrent()
        assertEquals(listOf("m7", "m100"), shown())
        assertEquals(ChatOlder.MAYBE, older())
    }

    /** The relay's side: a group of messages 1..n, served newest first. */
    private fun answer(from: Int, stored: IntRange, extra: List<Pair<Int, Int>> = emptyList()): Int {
        val open = reqs().drop(from).filter { "\"kinds\":[9]" in it }
        for (req in open) {
            val until = Regex("\"until\":(\\d+)").find(req)?.groupValues?.get(1)?.toInt() ?: Int.MAX_VALUE
            val limit = Regex("\"limit\":(\\d+)").find(req)!!.groupValues[1].toInt()
            stored.reversed().filter { it <= until }.take(limit).forEach { message(sub(req), it) }
            extra.forEach { (n, at) -> message(sub(req), n, at) }
            relay.relay("""["EOSE","${sub(req)}"]""")
        }
        return reqs().size
    }
    private fun TestScope.toTheTop(from: Int, stored: IntRange) {
        var at = from
        repeat(60) {
            g.older.load(ref); runCurrent()
            at = answer(at, stored); advanceTimeBy(100); runCurrent()
            if (older() == ChatOlder.NONE) return
        }
    }

    @Test fun `one message with an old date, before or after the first answer, hides nothing`() = runTest(scheduler) {
        g.start(); runCurrent()
        val at = answer(0, 1..950, extra = listOf(2_000 to 120)); runCurrent()
        val content = sub(reqs().first { "\"kinds\":[9]" in it })
        message(content, 2_001, 90); message(content, 951); advanceTimeBy(100); runCurrent()
        toTheTop(at, 1..951)
        assertEquals(ChatOlder.NONE, older())
        assertEquals(953, shown().toSet().size)
    }

    @Test fun `what was missed while the line was down is read down to what we have`() = runTest(scheduler) {
        g.start(); runCurrent()
        var at = answer(0, 1..300); advanceTimeBy(100); runCurrent()
        relay.disconnect(); runCurrent()
        relay.connect(); advanceTimeBy(100); runCurrent()
        repeat(20) { at = answer(at, 1..1_300); advanceTimeBy(100); runCurrent() }
        val held = shown().toSet()
        assertEquals("no scrolling needed", emptyList<Int>(), (101..1_300).filter { "m$it" !in held })
        toTheTop(at, 1..1_300)
        assertEquals(1_300, shown().toSet().size)
    }
}
