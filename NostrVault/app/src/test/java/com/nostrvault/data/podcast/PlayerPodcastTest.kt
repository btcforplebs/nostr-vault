package com.nostrvault.data.podcast

import com.nostrvault.data.audio.AudioCommentTarget
import com.nostrvault.data.audio.AudioZapRecipient
import com.nostrvault.relay.HavenBridge
import com.nostrvault.service.audio.AudioSource
import com.nostrvault.service.music.PlayerTrack
import com.nostrvault.ui.screens.audio.audioCommentTarget
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Who the player's and the pages' podcast zap pays, and what it names. Twin of PlayerPodcastTests.swift. */
class PlayerPodcastTest {
    private val npub = HavenBridge.encodeNpub("3b".repeat(32))!!
    private val episode = PodcastId.Episode("https://show.example/episodes/42/")

    @Test
    fun rssShowPaysTheNpubItsFeedNamesAsLinkedByTheFeed() {
        val podcast = PlayerPodcast(PodcastShowRef.Feed("https://show.example/feed.xml"), episode, "https://show.example/42")
        val who = podcast.podcaster(npub)!!
        assertEquals(AudioZapRecipient.podcasterHex(npub), who.pubkey)
        assertTrue("a feed's own claim, never verified", who.linkedByFeed)
        assertEquals("https://show.example/feed.xml", podcast.feedUrl)
    }

    @Test
    fun rssShowWithNoOrBadNpubHasNoZap() {
        val podcast = PlayerPodcast(PodcastShowRef.Feed("https://show.example/feed.xml"), episode, null)
        assertNull(podcast.podcaster(null))
        assertNull("bad checksum", podcast.podcaster(npub.dropLast(1) + (if (npub.endsWith("x")) "y" else "x")))
        assertNull(podcast.podcaster("nsec1qqqq"))
    }

    /** Tron M1 (F4 review): a Nostr show pays its verified host, never the show key, whose kind 0 a leaked key could edit. */
    @Test
    fun nostrShowPaysItsVerifiedHostNotItsOwnKey() {
        val key = "ab".repeat(32)
        val host = "cd".repeat(32)
        val podcast = PlayerPodcast(PodcastShowRef.Nostr(key.uppercase()), episode, null)
        assertNull("no verified host: nobody, whatever a feed says", podcast.podcaster(npub))
        assertNull("the show key itself never", podcast.podcaster(null, listOf(key)))
        val who = podcast.podcaster(npub, listOf(key, host.uppercase()))!!
        assertEquals(host, who.pubkey)
        assertFalse(who.linkedByFeed)
        assertNull(podcast.feedUrl)
        assertNull(PlayerPodcast(PodcastShowRef.Nostr("not-a-key"), null, null).podcaster(null, listOf("not-a-key")))
    }

    @Test
    fun zapNamesTheEpisodeWithNip73Tags() {
        val podcast = PlayerPodcast(PodcastShowRef.Feed("https://show.example/feed.xml"), episode, "https://show.example/42")
        assertEquals(
            listOf(
                listOf("i", "podcast:item:guid:https://show.example/episodes/42/", "https://show.example/42"),
                listOf("k", "podcast:item:guid"),
            ),
            podcast.zapItem.tags,
        )
        assertEquals("no guid: the zap names only the person", emptyList<List<String>>(),
            PlayerPodcast(PodcastShowRef.Feed("u"), null, null).zapItem.tags)
    }

    @Test
    fun playingAnEpisodeCarriesItsShowIntoThePlayer() {
        val ref = PodcastEpisodeRef(
            playKey = "g", title = "T", showTitle = "S", show = PodcastShowRef.Feed("https://a/rss"),
            audioUrl = "https://a/1.mp3", link = "https://a/ep", podcastId = PodcastId.Episode("g"),
        )
        val track = PodcastPlayback.track(ref)
        assertEquals(PlayerPodcast(PodcastShowRef.Feed("https://a/rss"), PodcastId.Episode("g"), "https://a/ep"), track.podcast)
        // The player's comments name the episode with its web page as the hint.
        assertEquals(AudioCommentTarget.Podcast(PodcastId.Episode("g"), "https://a/ep"), audioCommentTarget(track))
        // An episode with no guid plays (keyed by its audio URL) but has nothing to comment on.
        val noGuid = PodcastPlayback.track(ref.copy(playKey = "https://a/1.mp3", podcastId = null))
        assertNull(audioCommentTarget(noGuid))
        // A track from elsewhere with only a source keeps the old behaviour.
        val bare = PlayerTrack("x", "T", "S", null, "https://a/1.mp3", null, source = AudioSource.Episode("g2"))
        assertEquals(AudioCommentTarget.Podcast(PodcastId.Episode("g2"), null), audioCommentTarget(bare))
    }

    @Test
    fun showIdIsTheFeedGuidElseDerivedFromItsUrl() {
        assertEquals(PodcastId.Show("abc"), PodcasterZap.showId(PodcastFeed(title = "X", declaredGuid = "abc"), "https://podnews.net/rss"))
        assertEquals(PodcastId.Show("9b024349-ccf0-5f69-a609-6b82873eab3c"), PodcasterZap.showId(PodcastFeed(title = "X"), "https://podnews.net/rss"))
    }
}
