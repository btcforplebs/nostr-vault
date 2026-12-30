package com.nostrvault.service.groups

import com.nostrvault.data.model.LiveStream
import com.nostrvault.data.model.groups.RelayFeed
import com.nostrvault.data.model.groups.RelayPageAnswer
import com.nostrvault.data.model.groups.RelayPageInfo
import com.nostrvault.data.model.groups.RelayService
import com.nostrvault.data.model.groups.RelayServiceRules.Answer
import com.nostrvault.data.remote.WebSocketClient
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** A relay's page asks only while it is open, and keeps only whole answers (RelayPageReader, RelayPageChecks, RelayPageStore). */
@OptIn(ExperimentalCoroutinesApi::class)
class RelayPageReaderTest {
    private val url = "wss://groups.example.com"
    private val web = "https://groups.example.com"
    private val key = "a".repeat(64)
    private val host = "b".repeat(64)
    private val store = RelayPageStore(FakePrefs())
    private val relays = mutableListOf<FakeGroupRelay>()
    private val asked = mutableListOf<RelayPageChecks.Ask>()

    private val pyramid = """{"name":"Trailhead","self":"$key","supported_nips":[1,29,50],"software":"${RelayPageInfo.PYRAMID}"}"""
    private val answers = mutableMapOf(
        "$web" to Answer(200, body = pyramid),
        "$web/" to Answer(200, body = """<nav><a href="/popular/">popular</a><a href="/inbox/">inbox</a></nav>"""),
        "$web/popular" to Answer(200, body = """{"name":"popular","self":"$key"}"""),
        "$web/stream/live/${"0".repeat(64)}.m3u8" to Answer(403, body = "no publisher"),
        "$web/stream/live/$host.m3u8" to Answer(200, body = "#EXTM3U"),
        "$web/upload" to Answer(401, mapOf("x-reason" to "no")),
    )
    /** What isn't in [answers]: 404, or null when nobody answers. */
    private var otherwise: Answer? = Answer(404)

    private var said: RelayPageChecks.Said? = RelayPageChecks.Said(RelayFeed.Readers.ANYONE)
    private val readersAsked = mutableListOf<String>()

    private val checks = RelayPageChecks(ask = { asked += it; answers[it.url] ?: otherwise }, readers = { readersAsked += it; said })

    private fun TestScope.reader(allows: Boolean = true, services: Boolean = true) = StandardTestDispatcher(testScheduler).let { d ->
        RelayPageReader(
            url, backgroundScope, d, d, store, connect = { FakeGroupRelay(it).also { r -> relays += r } }, verify = { true },
            checks = checks, allows = { allows }, batchMs = 0, services = services,
        )
    }

    private fun req(name: String) = relays.last().sent.filter { it.startsWith("[\"REQ\"") && it.contains(name) }
    private fun event(sub: String, n: Int, kind: Int, tags: String, by: String = key, at: Long = 5) = relays.last().relay(
        """["EVENT","$sub",{"id":"${n.toString().padStart(64, '0')}","pubkey":"$by","created_at":$at,"kind":$kind,"tags":$tags,"content":"","sig":""}]""",
    )

    @Test fun aRelaysChatsInMessagesAskOnlyForItsGroups() = runTest {
        val r = reader(services = false)
        r.start(); runCurrent()
        event("rp-list", 1, 39000, """[["d","w"],["name","Walkers"]]""")
        relays.last().relay("""["EOSE","rp-list"]"""); runCurrent()
        assertEquals(listOf("Walkers"), r.state.value.groups.map { it.info.name })
        assertTrue(r.state.value.listed)
        assertEquals("only who the relay is, none of its services", listOf(web), asked.map { it.url })
        assertTrue(req("rp-live").isEmpty())
        r.stop()
        asked.clear()
        reader(services = false).also { it.start(); runCurrent(); it.stop() }
        assertTrue("known by now", asked.isEmpty())
    }

    @Test fun thePageReadsTheRelayThenLetsGo() = runTest {
        val r = reader()
        assertTrue("nothing before it opens", asked.isEmpty() && relays.isEmpty())
        r.start(); runCurrent()
        event("rp-list", 1, 39000, """[["d","w"],["name","Walkers"]]""")
        event("rp-list", 2, 39000, """[["d","c"],["name","Club"],["closed"]]""")
        relays.last().relay("""["EOSE","rp-list"]"""); runCurrent()
        assertEquals(listOf("Club", "Walkers"), r.state.value.groups.map { it.info.name })
        assertTrue(r.state.value.listed)
        assertTrue("the open one only", req("rp-last-").single().let { "\"w\"" in it && "\"c\"" !in it })

        event("rp-live", 3, LiveStream.KIND, """[["d","s"],["status","live"],["streaming","$web/stream/live/$host.m3u8"]]""", by = host)
        relays.last().relay("""["EOSE","rp-live"]"""); runCurrent()
        assertEquals(listOf(host), r.state.value.live.map { it.authorPubkey })

        val found = r.state.value.answer!!
        assertEquals(listOf(RelayService.STREAMING, RelayService.FILES, RelayService.SEARCH), found.services)
        assertEquals(RelayFeed.Readers.ANYONE, found.feeds.single().readers)
        assertEquals("a feed that says nothing isn't listed", listOf("Popular"), found.feeds.map { it.title })
        assertEquals("Trailhead", store.info(url)?.name)
        assertEquals(found, store.answer(url))
        assertTrue("nothing published, no sign-in", relays.last().sent.all { it.startsWith("[\"REQ\"") || it.startsWith("[\"CLOSE\"") })

        r.stop()
        assertEquals(WebSocketClient.ConnectionState.DISCONNECTED, relays.last().connectionState.value)
        // Within the day: the page opens again without asking what it runs.
        asked.clear()
        val again = reader()
        again.start(); runCurrent()
        assertEquals(found, again.state.value.answer)
        assertTrue(asked.isEmpty())
    }

    @Test fun aHalfAnswerShowsButIsAskedAgain() = runTest {
        otherwise = null
        val r = reader()
        r.start(); runCurrent()
        assertTrue(RelayService.STREAMING in r.state.value.answer!!.services)
        assertNull(store.answer(url))
    }

    @Test fun aFeedThatDoesntSayWhoMayReadItIsAskedAgainNextTime() = runTest {
        answers["$web/inbox"] = Answer(200, body = """{"name":"inbox","self":"$key"}""")
        said = null
        val r = reader()
        r.start(); runCurrent()
        assertEquals(listOf("Inbox", "Popular"), r.state.value.answer!!.feeds.map { it.title })
        assertEquals("the second isn't tried after no answer", listOf("$url/inbox"), readersAsked)
        assertNull(store.answer(url))
    }

    @Test fun aRelayThatMayNotBeAskedIsNot() = runTest {
        val r = reader(allows = false)
        r.start(); runCurrent()
        assertTrue(r.state.value.unreachable)
        assertTrue(asked.isEmpty() && relays.isEmpty())
    }

    @Test fun anotherRelayIsAskedOnlyWhatItSaysItself() = runTest {
        answers[web] = Answer(200, body = """{"name":"Plain","pubkey":"$key","supported_nips":[1,50]}""")
        val r = reader()
        r.start(); runCurrent()
        assertEquals(listOf(web), asked.map { it.url })
        assertEquals(RelayPageAnswer(listOf(RelayService.SEARCH)), r.state.value.answer)
    }

    @Test fun aRelayNobodyAnswersAtSaysSo() = runTest {
        answers.clear(); otherwise = null
        val r = reader()
        r.start(); runCurrent()
        assertTrue(r.state.value.unreachable)
        assertTrue(relays.isEmpty())
        r.stop()
        advanceTimeBy(60_000); runCurrent()
        assertEquals("not asked again by itself", 1, asked.size)
    }

    @Test fun privateAndMeshAddressesAreRefused() = runTest {
        for (relay in listOf("ws://groups.example.com", "wss://127.0.0.1", "wss://192.168.1.4", "wss://localhost", "wss://npub1x.fips")) {
            assertFalse(relay, RelayPageChecks.allows(relay))
        }
    }

    @Test fun answersLastADayAndOnlyFortyRelaysAreKept() {
        val answer = RelayPageAnswer(listOf(RelayService.CODE))
        store.keep(answer, url, now = 0)
        assertNull("nothing without its info page", store.answer(url, now = 0))
        store.remember(RelayPageInfo(name = "A"), url, now = 1)
        store.keep(answer, url, now = 1)
        assertEquals(answer, store.answer(url, now = RelayPageStore.KEPT_MS))
        assertNull(store.answer(url, now = RelayPageStore.KEPT_MS + 1))
        repeat(RelayPageStore.CAP) { store.remember(RelayPageInfo(name = "$it"), "wss://r$it", now = 10L + it) }
        assertEquals(RelayPageStore.CAP, store.entries.value.size)
        assertNull("the oldest goes", store.info(url))
        assertNotNull(store.info("wss://r0"))
    }

    @Test fun whatWasKeptIsReadBack() {
        val prefs = FakePrefs()
        RelayPageStore(prefs).run {
            remember(RelayPageInfo(name = "A", nips = listOf(29)), url, now = 1)
            keep(RelayPageAnswer(listOf(RelayService.VOICE), listOf(RelayFeed(RelayFeed.Kind.POPULAR, "/p", readers = RelayFeed.Readers.MEMBERS))), url, now = 1)
        }
        val back = RelayPageStore(prefs)
        assertEquals("A", back.info(url)?.name)
        assertEquals("/p", back.answer(url, now = 2)?.feeds?.single()?.path)
    }
}
