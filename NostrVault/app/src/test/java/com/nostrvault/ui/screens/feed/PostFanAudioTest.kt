package com.nostrvault.ui.screens.feed

import com.nostrvault.ui.screens.podcasts.PodcastsPage
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** The Post fan's Episode: where it lands by the shows you publish (twin of Apple #3172). */
class PostFanAudioTest {
    @Test fun noShowStartsANewShow() {
        assertEquals(PodcastsPage.NewShow, PostFanAudio.episodePage(emptyList()))
    }

    @Test fun oneShowGoesStraightToItsNewEpisode() {
        assertEquals(PodcastsPage.NewEpisode("a".repeat(64)), PostFanAudio.episodePage(listOf("a".repeat(64))))
    }

    @Test fun severalShowsLandOnTheShowListToPick() {
        assertNull(PostFanAudio.episodePage(listOf("a".repeat(64), "b".repeat(64))))
    }
}
