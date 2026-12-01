package com.nostrvault.ui.screens.audio

import com.nostrvault.data.model.FeedMenuSettings
import com.nostrvault.data.model.FeedMode
import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * The Music feed shows as "Audio" (Audio plan B1) but keeps its stored enum name, so feed choices, menu order and
 * layouts saved as "MUSIC" still load. iOS: AudioFeedNameTests.swift.
 */
class AudioFeedNameTest {
    @Test
    fun musicFeedShowsAsAudio() {
        assertEquals("Audio", FeedMode.MUSIC.displayName)
    }

    @Test
    fun savedMusicChoiceStillLoads() {
        assertEquals("MUSIC", FeedMode.MUSIC.name)
        assertEquals(FeedMode.MUSIC, FeedMode.entries.find { it.name == "MUSIC" })
        val order = FeedMenuSettings.menuOrder(FeedMenuSettings.Stored(order = "MUSIC,FOLLOWING"))
        assertEquals(FeedMode.MUSIC, order.first())
    }

    @Test
    fun tabsAreMusicThenPodcasts() {
        assertEquals(listOf("Music", "Podcasts"), AudioTab.entries.map { it.title })
    }
}
