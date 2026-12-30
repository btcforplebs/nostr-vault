package com.nostrvault.service.groups

import com.nostrvault.data.model.FeedNote
import java.io.File
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** The Groups feed's posts: one relay and no other, saved ones first, no gaps, new ones wait (GroupsFeedReader, GroupsFeedBook). */
@OptIn(ExperimentalCoroutinesApi::class)
class GroupsFeedReaderTest {
    @get:Rule val folder = TemporaryFolder()

    private val url = "wss://groups.example.com"
    private val other = "wss://other.example.com"
    private val me = "e".repeat(64)
    private val friend = "a".repeat(64)
    private val stranger = "b".repeat(64)
    private val relays = mutableListOf<FakeGroupRelay>()
    private val blocked = mutableSetOf<String>()
    private var trust: Set<String>? = setOf(friend)
    private var found = Triple(false, false, false)

    private val events = object : GroupsFeedReader.Events {
        override fun arrived(posts: List<Pair<FeedNote, JsonObject>>) {}
        override fun found(relay: String, notes: Boolean, media: Boolean, complete: Boolean) { found = Triple(notes, media, complete) }
        override fun stream(relay: String, event: JsonObject) {}
        override fun streamsListed(relay: String) {}
    }

    private fun TestScope.reader() = GroupsFeedReader(
        backgroundScope, StandardTestDispatcher(testScheduler), GroupsFeedFiles(folder.root),
        connect = { FakeGroupRelay(it).also { r -> relays += r } }, verify = { true }, neverConnect = { it in blocked },
        gate = { GroupsFeedBook.Gate(trust = trust, me = me) }, events = events,
    )

    private fun id(n: Int) = n.toString().padStart(64, '0')
    private fun json(n: Int, at: Long, by: String = friend, tags: String = "[]", text: String = "post $n") =
        """{"id":"${id(n)}","pubkey":"$by","created_at":$at,"kind":1,"tags":$tags,"content":"$text","sig":""}"""
    private fun obj(n: Int, at: Long, by: String = friend, tags: String = "[]") = Json.parseToJsonElement(json(n, at, by, tags)).jsonObject

    private fun FakeGroupRelay.post(sub: String, n: Int, at: Long, by: String = friend, tags: String = "[]", text: String = "post $n") =
        relay("""["EVENT","$sub",${json(n, at, by, tags, text)}]""")
    private fun FakeGroupRelay.eose(sub: String) = relay("""["EOSE","$sub"]""")
    private fun FakeGroupRelay.older(): String? = sent.lastOrNull { it.startsWith("[\"REQ\",\"gf-old-") }?.substringAfter("[\"REQ\",\"")?.substringBefore("\"")
    private fun List<FeedNote>.numbers() = map { it.id.toInt() }

    @Test
    fun `saved posts show before the relay answers, and only that relay is dialled`() = runTest {
        GroupsFeedFiles(folder.root).save(GroupsFeedFiles.Posts(100, listOf(obj(1, 100))), me, url)
        val reader = reader()
        reader.start(url, url, me); runCurrent()
        assertEquals(listOf(1), reader.state.value.notes.numbers())
        assertEquals(listOf(url), relays.map { it.url })
        relays[0].post("gf-new", 2, 200); relays[0].eose("gf-new"); advanceTimeBy(1_000); runCurrent()
        assertEquals("it stays at the top", listOf(2), reader.state.value.notes.numbers().take(1))
        // Another relay: the first line closes, and the last one's posts are not shown for it.
        reader.start(other, other, me); runCurrent()
        assertEquals(1, relays[0].disconnects)
        assertEquals(other, reader.state.value.address)
        assertTrue(reader.state.value.notes.isEmpty())
    }

    @Test
    fun `Never Connect dials nothing, and stops an open one`() = runTest {
        blocked += url
        val reader = reader()
        reader.start(url, url, me); runCurrent()
        assertTrue(relays.isEmpty())
        assertEquals(GroupsFeedReader.Phase.NEVER_CONNECT, reader.state.value.phase)
        blocked.clear()
        reader.neverConnectChanged(); runCurrent()
        reader.start(url, url, me); runCurrent()
        assertEquals(1, relays.size)
        blocked += url
        reader.neverConnectChanged(); runCurrent()
        assertEquals(1, relays[0].disconnects)
        assertEquals(GroupsFeedReader.Phase.NEVER_CONNECT, reader.state.value.phase)
    }

    @Test
    fun `new posts wait while you read, and go in at the top`() = runTest {
        val reader = reader()
        reader.start(url, url, me); runCurrent()
        for (n in 1..12) relays[0].post("gf-new", n, 100L + n)
        relays[0].eose("gf-new"); advanceTimeBy(1_000); runCurrent()
        reader.isAtTop(false); runCurrent()
        relays[0].post("gf-new", 20, 500); advanceTimeBy(1_000); runCurrent()
        assertEquals(1, reader.state.value.waiting)
        assertEquals(12, reader.state.value.notes.first().id.toInt())
        reader.isAtTop(true); runCurrent()
        assertEquals(0, reader.state.value.waiting)
        assertEquals(20, reader.state.value.notes.first().id.toInt())
    }

    @Test
    fun `older posts are asked for before the oldest event seen, even when a page can't show`() = runTest {
        val reader = reader()
        reader.start(url, url, me); runCurrent()
        relays[0].post("gf-new", 1, 1_000)
        relays[0].post("gf-new", 2, 900, tags = """[["h","club"]]""")
        relays[0].eose("gf-new"); advanceTimeBy(100); runCurrent()
        assertTrue(relays[0].sent.last { "gf-old-" in it }.contains("\"until\":899"))
        val first = relays[0].older()!!
        relays[0].post(first, 3, 800, tags = """[["h","club"]]"""); relays[0].eose(first); advanceTimeBy(100); runCurrent()
        assertTrue(relays[0].sent.last { it.startsWith("[\"REQ\"") }.contains("\"until\":799"))
        val second = relays[0].older()!!
        relays[0].post(second, 4, 700); relays[0].eose(second); advanceTimeBy(1_000); runCurrent()
        assertEquals("a group's own messages stay out", listOf(1, 4), reader.state.value.notes.numbers())
        relays[0].eose(relays[0].older()!!); advanceTimeBy(1_000); runCurrent()
        assertEquals(Triple(true, false, true), found)
        assertFalse(reader.state.value.loadingOlder)
    }

    @Test
    fun `at the end of a long list, pages with nothing to show are passed over, five at most`() = runTest {
        val reader = reader()
        reader.start(url, url, me); runCurrent()
        for (n in 1..20) relays[0].post("gf-new", n, 10_000L - n)
        relays[0].eose("gf-new"); advanceTimeBy(1_000); runCurrent()
        assertNull("enough to scroll", relays[0].older())
        reader.older(); runCurrent()
        var pages = 0
        var last: String? = null
        while (relays[0].older() != last) {
            last = relays[0].older()!!
            relays[0].post(last, 100 + pages, 5_000L - pages, tags = """[["h","club"]]"""); relays[0].eose(last); runCurrent()
            pages++
        }
        assertEquals(6, pages)
        assertFalse(reader.state.value.loadingOlder)
    }

    @Test
    fun `your Web of Trust decides, and says when it hides everything`() = runTest {
        val reader = reader()
        reader.start(url, url, me); runCurrent()
        relays[0].post("gf-new", 1, 100, by = stranger); relays[0].eose("gf-new"); advanceTimeBy(1_000); runCurrent()
        assertTrue(reader.state.value.onlyHidden)
        assertTrue(reader.state.value.notes.isEmpty())
        trust = null
        reader.regate(); runCurrent()
        assertEquals(listOf(1), reader.state.value.notes.numbers())
        assertFalse(reader.state.value.onlyHidden)
    }

    @Test
    fun `a relay that won't answer says why, and the line keeps trying`() = runTest {
        val reader = reader()
        reader.start(url, url, me); runCurrent()
        relays[0].relay("""["CLOSED","gf-new","restricted: members only"]"""); runCurrent()
        assertEquals(GroupsFeedReader.Phase.MEMBERS_ONLY, reader.state.value.phase)
        reader.start(other, other, me); runCurrent(); advanceTimeBy(GroupsFeedReader.ANSWER_MS + 1); runCurrent()
        assertEquals(GroupsFeedReader.Phase.NO_ANSWER, reader.state.value.phase)
        assertEquals(0, relays[1].disconnects)
    }

    @Test
    fun `a relay with nothing but group chats says so, and counts as read`() = runTest {
        val reader = reader()
        reader.start(url, url, me); runCurrent()
        relays[0].relay("""["CLOSED","gf-new","blocked: invalid query, must have 'h', 'e' or 'a' tag"]"""); runCurrent()
        assertEquals(GroupsFeedReader.Phase.CHATS_ONLY, reader.state.value.phase)
        advanceTimeBy(GroupsFeedReader.ANSWER_MS + 1); runCurrent()
        assertEquals("it did answer", GroupsFeedReader.Phase.CHATS_ONLY, reader.state.value.phase)
        assertEquals(Triple(false, false, true), found)
    }

    @Test
    fun `off screen the line closes, a quick look away keeps it`() = runTest {
        val reader = reader()
        reader.start(url, url, me); runCurrent()
        reader.leave(); runCurrent(); advanceTimeBy(5_000)
        reader.start(url, url, me); runCurrent(); advanceTimeBy(60_000); runCurrent()
        assertEquals(0, relays[0].disconnects)
        reader.leave(); runCurrent(); advanceTimeBy(GroupsFeedReader.LINGER_MS + 1); runCurrent()
        assertEquals(1, relays[0].disconnects)
        assertEquals(1, relays.size)
    }

    @Test
    fun `a page that doesn't reach the saved posts leaves them out until the gap is read`() {
        val book = GroupsFeedBook(url, GroupsFeedBook.Gate()) { true }
        book.load(GroupsFeedFiles.Posts(100, listOf(obj(1, 100), obj(2, 110))))
        book.beginNewest()
        for (e in listOf(obj(9, 900), obj(8, 800))) { book.paged(e); book.add(e) }
        book.endNewest()
        assertEquals(listOf(9, 8), book.shown().notes.numbers())
        book.beginOlder()
        for (e in listOf(obj(5, 500), obj(2, 110), obj(1, 100))) { book.paged(e); book.add(e) }
        book.endOlder()
        assertEquals(listOf(9, 8, 5, 2, 1), book.shown().notes.numbers())
        assertEquals(100L, book.toSave()!!.floor)
    }

    @Test
    fun `a removed account's files go, and stay gone`() {
        val files = GroupsFeedFiles(folder.root)
        val posts = GroupsFeedFiles.Posts(1, listOf(obj(1, 1)))
        val gone = "d".repeat(64)
        // Other tests remove this account too, and the app remembers that for as long as it runs.
        GroupsFeedFiles.inUse(gone)
        files.save(posts, gone, url); files.save(posts, me, url)
        assertNotNull(files.posts(gone, url))
        GroupsFeedFiles.forget(folder.root, gone)
        files.save(posts, gone, url)
        assertNull(files.posts(gone, url))
        assertNotNull(files.posts(me, url))
        assertTrue(File(folder.root, "groups_feed").list()!!.none { it.startsWith(gone) })
        GroupsFeedFiles.inUse(gone)
        files.save(posts, gone, url)
        assertNotNull(files.posts(gone, url))
    }
}
