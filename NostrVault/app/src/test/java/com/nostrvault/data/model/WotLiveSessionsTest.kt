package com.nostrvault.data.model

import com.nostrvault.ui.components.WotLiveWords
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Who is live, read from relays' events and HiveTalk's answers. */
class WotLiveSessionsTest {
    private val now = 1_798_030_000L
    private fun pk(c: Char) = c.toString().repeat(64)
    private val service = pk('0')
    private val a = pk('a')
    private val b = pk('b')
    private val web = setOf(a, b)

    private fun stream(d: String, host: String = a, status: String = "live", vararg more: List<String>) =
        WotLiveEvent(d, service, now, listOf(listOf("d", d), listOf("status", status), listOf("p", host, "", "Host")) + more)

    private fun sessions(vararg events: WotLiveEvent, blocked: Set<String> = emptySet()) =
        WotLiveSessions.streams(events.toList(), web, blocked, now) { "https://zap.stream/${it.identifier}" }

    @Test fun aStrangersStreamCantLightUpYourFriend() {
        assertEquals(0, sessions(stream("x", host = pk('c'), more = arrayOf(listOf("p", a)))).size)
    }

    @Test fun aStreamsPeopleAreTheOnesOnYourWebHostFirst() {
        val s = sessions(stream("s", more = arrayOf(listOf("p", b), listOf("p", pk('c')), listOf("p", "nonsense")))).single()
        assertEquals(listOf(a, b), s.members)
        assertEquals(3, s.headcount)
        assertEquals("https://zap.stream/s", s.link)
        assertNull("nothing here can play it", s.stream)
        assertEquals(0, sessions(stream("s"), blocked = setOf(a)).size)
        assertEquals("nor by a blocked signer naming a friend as host", 0, sessions(stream("s"), blocked = setOf(service)).size)
        assertEquals(0, sessions(stream("s", status = "ended")).size)
    }

    @Test fun aPlaylistPlaysHereAndOnlyWebPagesAreLinks() {
        val s = sessions(stream("s", more = arrayOf(listOf("streaming", "https://x.example/l.m3u8")))).single()
        assertEquals("https://x.example/l.m3u8", s.stream?.streamingUrl)
        assertEquals("https://zap.stream/s", sessions(stream("s", more = arrayOf(listOf("streaming", "rtmp://x.example/l")))).single().link)
    }

    @Test fun theCardsWords() {
        val zap = sessions(stream("s", more = arrayOf(listOf("title", "Jam"), listOf("p", b)))).single()
        assertEquals("zap.stream", zap.source)
        assertEquals("Live: Jam", WotLiveWords.headline(zap, a))
        assertEquals("zap.stream · 2 here", WotLiveWords.place(zap))
        assertEquals("tunestr.io", sessions(stream("s", more = arrayOf(listOf("streaming", "https://www.tunestr.io/x")))).single().source)
        val bare = WotLiveSessions.streams(listOf(stream("s")), web, emptySet(), now).single()
        assertEquals("Live", WotLiveWords.place(bare))
        assertNull(bare.link)
        val room = WotLiveSessions.room("Tea", listOf("aaaaaaaa", b), null, WotLiveSessions.PrefixIndex(web), emptySet())!!
        assertEquals("Maybe in this room: Tea", WotLiveWords.headline(room, a))
        assertEquals("In room Tea", WotLiveWords.headline(room, b))
        assertEquals("HiveTalk · 2 here", WotLiveWords.place(room))
        assertEquals("in both: the stream", zap, WotLiveSessions.of(a, listOf(room, zap)))
        assertEquals(room, WotLiveSessions.of(b, listOf(room)))
        assertNull(WotLiveSessions.of(pk('c'), listOf(room, zap)))
    }

    @Test fun lastStartedFirst() {
        val rows = sessions(stream("old", more = arrayOf(listOf("starts", "5"))), stream("new", host = b, more = arrayOf(listOf("starts", "9"))))
        assertEquals(listOf("new", "old"), rows.map { it.stream?.identifier ?: it.id.substringAfterLast(':') })
    }

    private fun room(name: String, at: Long, vararg tags: List<String>) = WotLiveEvent("$name$at", service, at, listOf(listOf("room", name)) + tags)

    @Test fun aRoomsNewestWordCountsAndOnlyHiveTalkPagesOpen() {
        val said = WotLiveSessions.announces(listOf(
            room("r", 5, listOf("status", "open"), listOf("service", "https://honey.hivetalk.org/meet/r")),
            room("r", 4, listOf("status", "closed")),
            room("evil", 5, listOf("service", "https://evil.example/meet")),
            room("plain", 5, listOf("service", "http://honey.hivetalk.org/x")),
        ))
        assertEquals("open", said["r"]?.status)
        assertEquals("https://honey.hivetalk.org/meet/r", said["r"]?.page)
        assertNull(said["evil"]?.page)
        assertNull(said["plain"]?.page)
        assertEquals("https://honey.hivetalk.org/meet/a%20b%2Fc", WotLiveSessions.hiveRoomPage("a b/c"))
    }

    @Test fun runningRoomsAreAskedEvenWhenSomeoneSaysTheyAreClosed() {
        val said = mapOf(
            "run" to WotLiveSessions.RoomAnnounce("", null, "closed", now),
            "shut" to WotLiveSessions.RoomAnnounce("", null, "Private", now),
            "new" to WotLiveSessions.RoomAnnounce("", null, "open", now),
            "newer" to WotLiveSessions.RoomAnnounce("", null, null, now + 1),
            "old" to WotLiveSessions.RoomAnnounce("", null, "open", now - 90_000),
        )
        assertEquals(listOf("run", "newer", "new"), WotLiveSessions.roomsToAsk(listOf("run"), said, now, max = 9))
        assertEquals(listOf("run"), WotLiveSessions.roomsToAsk(listOf("run"), said, now, max = 1))
    }

    @Test fun hiveTalksAnswersInEveryShape() {
        for (list in listOf("""["r","hw_x",""]""", """{"rooms":[{"name":"r"},{"room_name":"hw_y"}]}""", """[{"roomName":"r"},7]""")) {
            assertEquals(list, listOf("r"), WotLiveSessions.roomNames(list))
        }
        assertEquals(emptyList<String>(), WotLiveSessions.roomNames("<html>"))
        val users = """{"participants":[{"identity":"3d189911"},{"identity":"Guest 12"},{"identity":"x","metadata":"{\"npub\":\"npub1x\"}"},
            {"pubkey":"$a"},{"attributes":{"pubkey":"$b"}},{"identity":"3d189911"},{"identity":"3D189911"},{"identity":"3d1"}]}"""
        assertEquals(listOf("3d189911", pk('d'), a, b), WotLiveSessions.pubkeys(users) { if (it == "npub1x") pk('d') else null })
    }

    @Test fun aShortKeyCountsOnlyWhenOnePersonHasIt() {
        val twin = "a".repeat(8) + "f".repeat(56)
        fun room(people: List<String>, web: Set<String>, blocked: Set<String> = emptySet()) =
            WotLiveSessions.room("r", people, null, WotLiveSessions.PrefixIndex(web), blocked)
        val s = room(listOf("aaaaaaaa", b, "cccccccc"), web)!!
        assertEquals(listOf(a, b), s.members)
        assertEquals(setOf(a), s.unconfirmed)
        assertEquals(3, s.headcount)
        assertNull(room(listOf("aaaaaaaa"), web + twin))
        assertNull(room(listOf(a), web, blocked = setOf(a)))
        assertEquals("the whole key settles it", emptySet<String>(), room(listOf("aaaaaaaa", a), web)!!.unconfirmed)
    }
}
