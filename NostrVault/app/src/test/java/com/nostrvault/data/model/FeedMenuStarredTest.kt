package com.nostrvault.data.model

import com.nostrvault.ui.screens.feed.FeedMenuStars
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * The feed picker lists at most six starred feeds, then More feeds (Logen
 * 2026-12-09). Same defaults and wording as the iOS and web twins.
 */
class FeedMenuStarredTest {
    private fun modes(stored: FeedMenuSettings.Stored) = FeedMenuSettings.menuModes(stored)

    @Test
    fun aNewInstallStarsTheSixDefaults() {
        assertEquals(
            listOf(FeedMode.FOLLOWING, FeedMode.DISCOVERY, FeedMode.POPULAR, FeedMode.MEDIA, FeedMode.REELS, FeedMode.LIVE),
            modes(FeedMenuSettings.Stored()),
        )
        assertEquals(listOf("Following", "Discover", "Popular", "Media", "diVines", "Live"), modes(FeedMenuSettings.Stored()).map { it.displayName })
    }

    @Test
    fun catchUpAndTheRestAreUnderMore() {
        val shown = modes(FeedMenuSettings.Stored())
        for (mode in listOf(FeedMode.CATCH_UP, FeedMode.BY_PERSON, FeedMode.RELAYS, FeedMode.GLOBAL, FeedMode.HASHTAGS, FeedMode.UNDERRATED, FeedMode.ARTICLES, FeedMode.RECIPES, FeedMode.MARKETPLACE, FeedMode.POLLS, FeedMode.MUSIC)) {
            assertEquals("$mode should be under More feeds", false, mode in shown)
        }
        // Every feed is still in the full list.
        assertEquals(FeedMode.entries, FeedMenuSettings.menuOrder(FeedMenuSettings.Stored()))
    }

    @Test
    fun aReaderWhoHidFeedsKeepsTheFirstSixTheyShowed() {
        // The old editor: everything shown except Global, Hashtags and Popular.
        val stored = FeedMenuSettings.Stored(hidden = "GLOBAL,HASHTAGS,POPULAR")
        assertEquals(
            listOf(FeedMode.FOLLOWING, FeedMode.BY_PERSON, FeedMode.DISCOVERY, FeedMode.CATCH_UP, FeedMode.UNDERRATED, FeedMode.MEDIA),
            modes(stored),
        )
    }

    @Test
    fun aReaderWhoReorderedKeepsTheirFirstSix() {
        val stored = FeedMenuSettings.Stored(order = "MUSIC,LIVE,FOLLOWING,RECIPES")
        assertEquals(
            // Polls is new to this saved order: it slots in after Live, its default neighbour.
            listOf(FeedMode.MUSIC, FeedMode.LIVE, FeedMode.POLLS, FeedMode.FOLLOWING, FeedMode.BY_PERSON, FeedMode.DISCOVERY),
            modes(stored),
        )
    }

    @Test
    fun aReaderWithFewerThanSixShownKeepsThemAll() {
        val hidden = FeedMode.entries.filter { it !in setOf(FeedMode.FOLLOWING, FeedMode.MUSIC) }.joinToString(",") { it.name }
        assertEquals(listOf(FeedMode.FOLLOWING, FeedMode.MUSIC), modes(FeedMenuSettings.Stored(hidden = hidden)))
    }

    @Test
    fun theStarredListWinsOverTheOldHiddenList() {
        val stored = FeedMenuSettings.Stored(order = "", hidden = "LIVE", starred = "LIVE,MUSIC")
        assertEquals(listOf(FeedMode.FOLLOWING, FeedMode.LIVE, FeedMode.MUSIC), modes(stored))
    }

    @Test
    fun starsFollowTheReadersOrder() {
        val stored = FeedMenuSettings.Stored(order = "MUSIC,FOLLOWING", starred = "FOLLOWING,MUSIC")
        assertEquals(listOf(FeedMode.MUSIC, FeedMode.FOLLOWING), modes(stored))
    }

    @Test
    fun followingIsAlwaysStarredAndCountsTowardTheSix() {
        // Saved lists without Following get it back, in the reader's order.
        assertEquals(listOf(FeedMode.FOLLOWING), modes(FeedMenuSettings.Stored(starred = "")))
        assertEquals(listOf(FeedMode.FOLLOWING, FeedMode.DISCOVERY), modes(FeedMenuSettings.Stored(starred = "DISCOVERY")))
        // A full list of six others: Following takes the last one's place.
        val six = "DISCOVERY,GLOBAL,POPULAR,CATCH_UP,MEDIA,LIVE"
        assertEquals(
            listOf(FeedMode.FOLLOWING, FeedMode.DISCOVERY, FeedMode.GLOBAL, FeedMode.POPULAR, FeedMode.CATCH_UP, FeedMode.MEDIA),
            modes(FeedMenuSettings.Stored(starred = six)),
        )
        // Moved down the order, it keeps its place there and still counts.
        val moved = modes(FeedMenuSettings.Stored(order = "MUSIC,LIVE,POLLS,MEDIA,REELS,ARTICLES,FOLLOWING", starred = "MUSIC,LIVE,POLLS,MEDIA,REELS,ARTICLES"))
        assertEquals(listOf(FeedMode.MUSIC, FeedMode.LIVE, FeedMode.POLLS, FeedMode.MEDIA, FeedMode.REELS, FeedMode.FOLLOWING), moved)
    }

    @Test
    fun anOldPickerWithFollowingMovedDownKeepsIt() {
        val stored = FeedMenuSettings.Stored(order = "MUSIC,LIVE,POLLS,MEDIA,REELS,ARTICLES,RECIPES,FOLLOWING")
        val shown = modes(stored)
        assertEquals(6, shown.size)
        assertEquals(FeedMode.FOLLOWING, shown.last())
    }

    @Test
    fun followingsStarCannotBeTurnedOff() {
        val six = FeedMenuSettings.DEFAULT_STARRED.toSet()
        assertEquals(six, FeedMenuStars.toggle(six, FeedMode.FOLLOWING))
        assertEquals(setOf(FeedMode.FOLLOWING), FeedMenuStars.toggle(emptySet(), FeedMode.FOLLOWING))
    }

    @Test
    fun aStoredListOverTheCapShowsOnlySix() {
        val stored = FeedMenuSettings.Stored(starred = FeedMode.entries.joinToString(",") { it.name })
        assertEquals(FeedMode.entries.take(6), modes(stored))
        assertEquals(FeedMode.FOLLOWING, FeedMode.entries.first())
    }

    @Test
    fun aRemovedFeedInTheStarredListIsDropped() {
        assertEquals(listOf(FeedMode.FOLLOWING, FeedMode.LIVE), modes(FeedMenuSettings.Stored(starred = "GONE_FEED,LIVE")))
    }

    @Test
    fun aSeventhStarIsRefused() {
        val six = FeedMenuSettings.DEFAULT_STARRED.toSet()
        assertNull(FeedMenuStars.toggle(six, FeedMode.CATCH_UP))
        assertEquals(six - FeedMode.LIVE, FeedMenuStars.toggle(six, FeedMode.LIVE))
        assertEquals(six - FeedMode.LIVE + FeedMode.CATCH_UP, FeedMenuStars.toggle(six - FeedMode.LIVE, FeedMode.CATCH_UP))
    }

    @Test
    fun theStarredRuleIsPure() {
        val defaults = listOf("a", "b", "c", "d", "e", "f", "g", "h")
        // Untouched: the default stars, plus the home feed.
        assertEquals(listOf("a", "b", "d"), FeedMenuOrder.starred(emptyList(), emptyList(), null, defaults, listOf("d", "b"), "a"))
        // Old hidden list: first max shown, home never hidden.
        assertEquals(listOf("a", "c", "d"), FeedMenuOrder.starred(emptyList(), listOf("a", "b"), null, defaults, listOf("d"), "a", max = 3))
    }
}
