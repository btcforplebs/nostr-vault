package com.nostrvault.service.music

import com.nostrvault.ui.screens.browser.WebMediaState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Audio plan B9 PR 5: what the pill and lock screen show for a page (iOS: WebPillInfoTests). */
class WebPageSourceTest {
    private fun state(title: String = "", artist: String = "", artwork: String? = null,
                      duration: Double? = 1800.0, live: Boolean = false) =
        WebMediaState(found = true, playing = true, hasPlayed = true, currentTime = 12.5, duration = duration,
                      live = live, title = title, artist = artist, artwork = artwork)

    @Test
    fun mediaSessionWins() {
        val page = WebPageSource.pageOf(state("Episode 12", "The Show", "https://a/l.jpg"), "Fountain", "fountain.fm")
        assertEquals(WebPagePlayer.Page("Episode 12", "The Show", "https://a/l.jpg", true, 12_500, 1_800_000, false), page)
    }

    @Test
    fun fallsBackToPageTitleAndHost() {
        val page = WebPageSource.pageOf(state(), "  My page ", "example.com")
        assertEquals("My page", page.title)
        assertEquals("example.com", page.artist)
        assertEquals("Web page", WebPageSource.pageOf(state(), "", "").title)
        assertEquals("", WebPageSource.pageOf(state(), "", "radio.example").artist)
    }

    @Test
    fun onlyWebArtworkAndLiveHasNoLength() {
        assertNull(WebPageSource.pageOf(state(artwork = "data:image/png;base64,AAA"), "", "h").artworkUrl)
        assertNull(WebPageSource.pageOf(state(artwork = "javascript:alert(1)"), "", "h").artworkUrl)
        val live = WebPageSource.pageOf(state(duration = null, live = true), "Radio", "h")
        assertTrue(live.live)
        assertNull(live.durationMs)
    }
}
