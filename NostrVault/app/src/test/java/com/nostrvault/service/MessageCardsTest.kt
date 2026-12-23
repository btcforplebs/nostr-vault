package com.nostrvault.service

import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.MessageLinks
import com.nostrvault.data.model.MessageRef
import com.nostrvault.data.model.QuoteRef
import com.nostrvault.relay.HavenBridge
import com.nostrvault.ui.navigation.CarriedEvent
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** Which relays a message card asks, and when. */
@OptIn(ExperimentalCoroutinesApi::class)
class MessageCardsTest {
    private val author = "a1".repeat(32)
    private val other = "b2".repeat(32)
    private val id = "cd".repeat(32)
    private val device = "ws://127.0.0.1:3355"
    private val mine = "wss://mine.example"
    private val theirs = "wss://theirs.example"
    private val picked = "wss://picked-by-the-sender.example"

    private val nevent = MessageLinks.ref(HavenBridge.encodeNevent(id, author, 1)!!)!!
    private val note = MessageLinks.ref(HavenBridge.hexToNote1(id)!!)!!
    private val article = MessageLinks.ref(HavenBridge.encodeNaddr("a-post", author, 30023)!!)!!

    /** Relays as a map of events; every one asked is written down. */
    private inner class Relays(val held: Map<String, List<CarriedEvent>> = emptyMap(), val down: Set<String> = emptySet()) : MessageCardSource {
        val asked = mutableListOf<String>()
        val authorLookups = mutableListOf<String>()
        val inMemory = mutableMapOf<String, FeedNote>()
        val deletedByYou = mutableSetOf<String>()
        var account = "me"
        var lists = listOf(theirs, "ws://localhost:4869", "ws://10.0.0.2")
        override fun account() = account
        override fun held(key: String) = inMemory[key]
        override fun isDeleted(id: String) = id in deletedByYou
        override fun deviceRelays() = listOf(device)
        override fun ownRelays() = listOf(device, mine)
        override suspend fun authorRelays(author: String): List<String> { authorLookups += author; return lists }
        override suspend fun ask(filter: JsonObject, relays: List<String>, onAnswered: () -> Unit): List<CarriedEvent> {
            asked += relays
            if (relays.any { it !in down }) onAnswered()
            return relays.filter { it !in down }.flatMap { held[it].orEmpty() }.filter { matches(filter, it) }
        }

        private fun matches(filter: JsonObject, e: CarriedEvent) = filter.all { (key, value) ->
            val wanted = value.jsonArray.map { it.jsonPrimitive.content }
            when (key) {
                "ids" -> e.id in wanted
                "kinds" -> e.kind.toString() in wanted
                "authors" -> e.pubkey in wanted
                else -> e.tags.any { it.size > 1 && "#${it[0]}" == key && it[1] in wanted }
            }
        }
    }

    private fun post(id: String = this.id, by: String = author, kind: Int = 1, at: Long = 10, tags: List<List<String>> = emptyList(), text: String = "hello") =
        CarriedEvent(id, by, at, kind, tags, text)
    private fun revision(id: String, at: Long) = post(id, kind = 30023, at = at, tags = listOf(listOf("d", "a-post")), text = id)
    private fun delete(vararg tag: String, by: String = author, at: Long = 20) = post("5e".repeat(32), by, 5, at, listOf(tag.toList()), "")

    private fun TestScope.cards(relays: Relays) = MessageCards(relays, TestScope(UnconfinedTestDispatcher(testScheduler)))
    private fun MessageCards.now(ref: MessageRef) = state(ref).value
    private fun text(state: MessageCardState) = (state as MessageCardState.Filled).note.content

    @Test fun drawingAsksOnlyTheRelayInsideTheApp() = runTest {
        val relays = Relays(mapOf(mine to listOf(post()), theirs to listOf(post())))
        val cards = cards(relays)
        for (ref in listOf(nevent, note, article)) {
            assertEquals(MessageCardState.TapToLoad, cards.now(ref))
            cards.lookOnDevice(ref)
            assertEquals(MessageCardState.TapToLoad, cards.now(ref))
        }
        assertEquals(setOf(device), relays.asked.toSet())
        assertEquals(emptyList<String>(), relays.authorLookups)
    }

    @Test fun aPostAlreadyHereFillsAtOnce() = runTest {
        val relays = Relays(mapOf(device to listOf(post())))
        val cards = cards(relays)
        cards.lookOnDevice(nevent)
        assertEquals("hello", text(cards.now(nevent)))
        relays.asked.clear()
        relays.inMemory[article.key] = FeedNote.fromEvent("e".repeat(64), author, "words", listOf(listOf("d", "a-post")), 1, 30023)
        assertEquals("words", text(cards.now(article)))
        assertEquals(emptyList<String>(), relays.asked)
    }

    @Test fun aTapAsksYourOwnRelaysAndNoOther() = runTest {
        val relays = Relays(mapOf(mine to listOf(post()), theirs to listOf(post())))
        val cards = cards(relays)
        cards.load(nevent)
        assertEquals("hello", text(cards.now(nevent)))
        assertEquals(setOf(device, mine), relays.asked.toSet())
        assertEquals(emptyList<String>(), relays.authorLookups)
    }

    @Test fun theAuthorsRelaysAreASecondTapOfTheirOwn() = runTest {
        val relays = Relays(mapOf(theirs to listOf(post())))
        val cards = cards(relays)
        cards.loadFromAuthor(nevent)
        assertEquals("not before the first look", MessageCardState.TapToLoad, cards.now(nevent))
        cards.load(nevent)
        assertEquals(MessageCardState.NotOnYourRelays, cards.now(nevent))
        assertTrue(theirs !in relays.asked)
        relays.asked.clear()
        cards.loadFromAuthor(nevent)
        assertEquals("hello", text(cards.now(nevent)))
        // Only the public ones on their list, and never the one in the link.
        assertEquals(setOf(theirs), relays.asked.toSet())
        assertTrue(picked !in relays.asked)
    }

    @Test fun nothingFoundSaysSoAndALinkWithNoAuthorHasNoSecondLook() = runTest {
        val relays = Relays()
        val cards = cards(relays)
        for (ref in listOf(nevent, note)) { cards.load(ref); cards.loadFromAuthor(ref) }
        assertEquals(MessageCardState.NotOnAuthorsRelays, cards.now(nevent))
        assertEquals(MessageCardState.NotOnYourRelays, cards.now(note))
        assertEquals(listOf(author), relays.authorLookups)
    }

    @Test fun withNoRelayReachableItCanBeTappedAgain() = runTest {
        val cards = cards(Relays(down = setOf(device, mine)))
        cards.load(nevent)
        assertEquals(MessageCardState.TapToLoad, cards.now(nevent))
    }

    @Test fun aDeletedPostSaysSoAndIsNeverAskedForAgain() = runTest {
        val relays = Relays(mapOf(mine to listOf(post(), delete("e", id))))
        val cards = cards(relays)
        cards.load(nevent)
        assertEquals(MessageCardState.Deleted, cards.now(nevent))
        relays.asked.clear()
        cards.load(nevent); cards.loadFromAuthor(nevent); cards.lookOnDevice(nevent)
        assertEquals(emptyList<String>(), relays.asked)
    }

    @Test fun onlyTheAuthorCanDeleteIt() = runTest {
        // The relay is asked for the author's requests; one by someone else must not count even if it is sent back.
        val relays = object : MessageCardSource by Relays(mapOf(mine to listOf(post()))) {
            override suspend fun ask(filter: JsonObject, relays: List<String>, onAnswered: () -> Unit) =
                listOf(post(), delete("e", id, by = other)).also { onAnswered() }
        }
        val cards = MessageCards(relays, TestScope(UnconfinedTestDispatcher(testScheduler)))
        cards.load(nevent)
        assertEquals("hello", text(cards.now(nevent)))
    }

    @Test fun anAddressTakesTheNewestRevisionAndADeleteNoOlderThanIt() = runTest {
        val a = "30023:$author:a-post"
        suspend fun result(vararg held: CarriedEvent): MessageCardState {
            val cards = cards(Relays(mapOf(mine to held.toList())))
            cards.load(article)
            return cards.now(article)
        }
        val old = revision("1".repeat(64), 10); val new = revision("2".repeat(64), 30)
        assertEquals(new.id, text(result(old, new)))
        assertEquals("written again after the delete", new.id, text(result(new, delete("a", a, at = 20))))
        assertEquals(MessageCardState.Deleted, result(old, delete("a", a, at = 20)))
    }

    @Test fun aPostYouDeletedYourselfSaysSo() = runTest {
        val relays = Relays(mapOf(mine to listOf(post())))
        val cards = cards(relays)
        cards.load(nevent)
        relays.deletedByYou += id
        assertEquals(MessageCardState.Deleted, cards.now(nevent))
    }

    @Test fun aLinkThatIsNotAPostAsksNothing() = runTest {
        val relays = Relays()
        val cards = cards(relays)
        for (kind in listOf(0, 3, 10002, 10050)) {
            val ref = MessageRef("x", QuoteRef.format(QuoteRef.Coordinate(kind, author, "")), author, kind)
            cards.lookOnDevice(ref); cards.load(ref); cards.loadFromAuthor(ref)
        }
        assertEquals(emptyList<String>(), relays.asked)
    }

    @Test fun eachAccountHasItsOwnAnswer() = runTest {
        val relays = Relays()
        val cards = cards(relays)
        cards.load(nevent)
        relays.account = "work"
        assertEquals(MessageCardState.TapToLoad, cards.now(nevent))
    }

    @Test fun onlyThisDevicesOwnRelayIsReadWhileDrawing() {
        for (url in listOf("ws://127.0.0.1:3355", "ws://127.0.0.1:3355/feed", "ws://localhost/")) assertTrue(url, AppMessageCardSource.isThisDevice(url))
        for (url in listOf("wss://vault.example", "ws://192.168.1.2:3355", "wss://127.0.0.1.example.com/feed", "wss://x@localhost.example")) {
            assertTrue(url, !AppMessageCardSource.isThisDevice(url))
        }
    }
}
