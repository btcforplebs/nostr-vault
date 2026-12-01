package com.nostrvault.data.audio

import com.nostrvault.data.model.MuteRules
import com.nostrvault.data.model.MutedThings
import com.nostrvault.data.model.WebGate
import com.nostrvault.data.podcast.PodcastId
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Audio plan B7: comments and likes on songs and podcast items. Pure tag and tally rules only: nothing here signs or
 * posts. iOS: AudioCommentsTests.swift, the same cases.
 */
class AudioCommentsTest {
    private fun key(c: Char) = c.toString().repeat(64)
    private val me = key('0')
    private val follow = key('1')
    private val hop2 = key('2')
    private val stranger = key('3')
    private val artist = key('a')
    private val blockedKey = key('5')
    private val web = WebGate.Web(own = setOf(me), web = setOf(follow, blockedKey), loose = setOf(hop2))
    private val blocked = setOf(blockedKey)

    private val address = "36787:$artist:song-1"
    private val track = AudioCommentTarget.track(address)!!
    private val episode = AudioCommentTarget.Podcast(PodcastId.Episode("https://show.example/ep/1/"), "https://fountain.fm/episode/x")
    private val episodeValue = "podcast:item:guid:https://show.example/ep/1/"

    private var serial = 0
    private fun ev(kind: Int, by: String, at: Long = 1_000, tags: List<List<String>>, content: String = "nice", id: String? = null): AudioEvent {
        serial++
        return AudioEvent(id ?: "ev$serial", by, at, kind, tags, content)
    }

    private fun tally(events: List<AudioEvent>, target: AudioCommentTarget, now: Long = 10_000_000, mutes: MuteRules = MuteRules.NONE) =
        AudioComments.tally(events, target, web, blocked, mutes, now)

    @Test
    fun trackAddressMustBeKindHexKeyAndD() {
        assertNotNull(AudioCommentTarget.track(address))
        assertNull(AudioCommentTarget.track("36787:$artist"))
        assertNull(AudioCommentTarget.track("36787:nothex:song"))
        assertNull(AudioCommentTarget.track("x:$artist:song"))
        assertNull(AudioCommentTarget.track("36787:$artist:"))
        assertEquals("36787:$artist:a:b", AudioCommentTarget.track("36787:$artist:a:b")?.value)
        assertEquals(artist, track.author)
        assertEquals("36787", track.kindValue)
    }

    @Test
    fun filtersReadNotesOnlyForPodcasts() {
        val t = track.filters()
        assertTrue(t[0].contains("\"kinds\":[1111,7,17]") && t[0].contains("\"#a\":[\"$address\"]"))
        assertTrue(t[1].contains("\"kinds\":[1111]") && t[1].contains("\"#A\":[\"$address\"]"))
        val p = episode.filters()
        assertTrue(p[0].contains("\"kinds\":[1,1111,7,17]") && p[0].contains("\"#i\":[\"$episodeValue\"]"))
        assertTrue(p[1].contains("\"#I\":[\"$episodeValue\"]"))
    }

    @Test
    fun topLevelEpisodeCommentTags() {
        assertEquals(listOf(
            listOf("I", episodeValue, "https://fountain.fm/episode/x"), listOf("K", "podcast:item:guid"),
            listOf("i", episodeValue, "https://fountain.fm/episode/x"), listOf("k", "podcast:item:guid"),
        ), episode.commentTags(relayHint = "wss://r"))
    }

    @Test
    fun topLevelTrackCommentTags() {
        assertEquals(listOf(
            listOf("A", address, "wss://r"), listOf("K", "36787"), listOf("P", artist),
            listOf("a", address, "wss://r"), listOf("k", "36787"), listOf("p", artist),
        ), track.commentTags(relayHint = "wss://r"))
    }

    @Test
    fun replyKeepsRootAndNamesParentComment() {
        val parent = AudioComment("c1", follow, 1, "hi", 1, null)
        assertEquals(listOf(
            listOf("I", episodeValue, "https://fountain.fm/episode/x"), listOf("K", "podcast:item:guid"),
            listOf("e", "c1", "wss://r", follow), listOf("k", "1"), listOf("p", follow),
        ), episode.commentTags(parent, "wss://r"))
    }

    @Test
    fun likeKindsAndTags() {
        assertEquals(7, track.likeKind)
        assertEquals(listOf(listOf("a", address), listOf("p", artist), listOf("k", "36787")), track.likeTags())
        assertEquals(17, episode.likeKind)
        assertEquals(listOf(listOf("i", episodeValue, "https://fountain.fm/episode/x"), listOf("k", "podcast:item:guid")), episode.likeTags())
    }

    private fun epComment(by: String, at: Long = 1_000, id: String? = null, content: String = "nice") =
        ev(1111, by, at, episode.commentTags(), content, id)

    @Test
    fun onlyWebAndHop2PassTheGateAndBlocksAreOut() {
        val t = tally(listOf(epComment(follow), epComment(hop2), epComment(stranger), epComment(blockedKey), epComment(me)), episode)
        assertEquals(setOf(follow, hop2, me), t.comments.map { it.pubkey }.toSet())
    }

    @Test
    fun mutedWordsHideComments() {
        val mutes = MuteRules(MutedThings(words = listOf("spoiler")))
        val t = tally(listOf(epComment(follow, content = "big spoiler here"), epComment(hop2, content = "fine")), episode, mutes = mutes)
        assertEquals(listOf(hop2), t.comments.map { it.pubkey })
    }

    @Test
    fun likesCountPeopleAndSkipDislikesAndOtherItems() {
        val t = tally(listOf(
            ev(17, follow, tags = episode.likeTags(), content = "+"),
            ev(17, follow, tags = episode.likeTags(), content = "🔥"),
            ev(7, hop2, tags = episode.likeTags(), content = "❤️"),
            ev(17, me, tags = episode.likeTags(), content = "-"),
            ev(17, me, tags = listOf(listOf("i", "podcast:item:guid:other"), listOf("k", "podcast:item:guid"))),
        ), episode)
        assertEquals(setOf(follow, hop2), t.likers)
    }

    @Test
    fun fountainKind1CountsForEpisodesNotTracks() {
        val note = ev(1, follow, tags = listOf(listOf("i", episodeValue), listOf("k", "podcast:item:guid"), listOf("client", "Fountain")))
        assertEquals(1, tally(listOf(note), episode).comments.size)
        assertTrue(tally(listOf(ev(1, follow, tags = listOf(listOf("a", address)))), track).comments.isEmpty())
    }

    @Test
    fun boostBotsAndEmptyNotesAreDropped() {
        val bot = ev(1, follow, tags = listOf(listOf("i", episodeValue), listOf("client", "BoostMeBuddy")))
        val empty = ev(1, follow, tags = listOf(listOf("i", episodeValue)), content = "  ")
        assertTrue(tally(listOf(bot, empty), episode).comments.isEmpty())
    }

    @Test
    fun repliesGroupUnderParentAndOrphansStayVisible() {
        val parent = AudioComment("top", follow, 1111, "x", 1_000, null)
        val t = tally(listOf(
            epComment(follow, 1_000, "top"),
            ev(1111, hop2, 1_200, episode.commentTags(parent), id = "r2"),
            ev(1111, me, 1_100, episode.commentTags(parent), id = "r1"),
            ev(1111, hop2, 1_300, listOf(listOf("I", episodeValue), listOf("e", "missing"), listOf("k", "1111")), id = "orphan"),
        ), episode)
        assertEquals(listOf("orphan", "top"), t.comments.map { it.id })
        assertEquals(listOf("r1", "r2"), t.replies["top"]?.map { it.id })
        assertEquals(4, t.commentCount)
    }

    @Test
    fun fountainReplyUsesNip10Marker() {
        val t = tally(listOf(
            ev(1, follow, 1_000, listOf(listOf("i", episodeValue)), id = "root"),
            ev(1, hop2, 1_100, listOf(listOf("i", episodeValue), listOf("e", "root", "", "reply")), id = "rep"),
        ), episode)
        assertEquals(listOf("root"), t.comments.map { it.id })
        assertEquals(listOf("rep"), t.replies["root"]?.map { it.id })
    }

    @Test
    fun futureDatedAndDuplicateEventsAreDropped() {
        val t = tally(listOf(epComment(follow, 9_000, "a"), epComment(follow, 9_000, "a"), epComment(follow, 99_000, "future")), episode, now = 10_000)
        assertEquals(listOf("a"), t.comments.map { it.id })
    }

    @Test
    fun trackCommentOnOtherAddressIsIgnored() {
        val other = AudioCommentTarget.track("36787:$artist:song-2")!!
        assertTrue(tally(listOf(ev(1111, follow, tags = other.commentTags())), track).comments.isEmpty())
    }

    @Test
    fun spamRulesMatchApple() {
        assertTrue(AudioSpamRules.isBotClient("Boostr_Bot"))
        assertTrue(AudioSpamRules.isBotClient("bullishBoosts"))
        assertTrue(!AudioSpamRules.isBotClient("Fountain"))
        assertTrue(AudioSpamRules.isFakeGuid("ffff-ffff-ffff"))
        assertTrue(AudioSpamRules.isSpam(AudioEvent("x", follow, 1, 1, listOf(listOf("r", "https://example.com/x")), "hi")))
    }
}
