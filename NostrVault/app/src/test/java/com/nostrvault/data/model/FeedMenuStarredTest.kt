package com.nostrvault.data.model

import com.nostrvault.ui.screens.feed.FeedMenuStars
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * The feed picker lists at most ten starred feeds (six until Logen
 * 2026-12-10, fa5006a0), then More feeds (Logen 2026-12-09). Same defaults
 * and wording as the iOS and web twins.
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
    fun aReaderWhoHidFeedsKeepsTheFirstTenTheyShowed() {
        // The old editor: everything shown except Global, Hashtags and Popular.
        val stored = FeedMenuSettings.Stored(hidden = "GLOBAL,HASHTAGS,POPULAR")
        assertEquals(
            listOf(
                FeedMode.FOLLOWING, FeedMode.BY_PERSON, FeedMode.DISCOVERY, FeedMode.CATCH_UP, FeedMode.UNDERRATED,
                FeedMode.MEDIA, FeedMode.RELAYS, FeedMode.REELS, FeedMode.ARTICLES, FeedMode.RECIPES,
            ),
            modes(stored),
        )
    }

    @Test
    fun aReaderWhoReorderedKeepsTheirFirstTen() {
        val stored = FeedMenuSettings.Stored(order = "MUSIC,LIVE,FOLLOWING,RECIPES")
        assertEquals(
            // Polls is new to this saved order: it slots in after Live, its default neighbour.
            listOf(
                FeedMode.MUSIC, FeedMode.LIVE, FeedMode.POLLS, FeedMode.FOLLOWING, FeedMode.BY_PERSON,
                FeedMode.DISCOVERY, FeedMode.GLOBAL, FeedMode.HASHTAGS, FeedMode.POPULAR, FeedMode.CATCH_UP,
            ),
            modes(stored),
        )
    }

    @Test
    fun aReaderWithFewerThanTenShownKeepsThemAll() {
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
    fun followingIsAlwaysStarredAndCountsTowardTheCap() {
        // Saved lists without Following get it back, in the reader's order.
        assertEquals(listOf(FeedMode.FOLLOWING), modes(FeedMenuSettings.Stored(starred = "")))
        assertEquals(listOf(FeedMode.FOLLOWING, FeedMode.DISCOVERY), modes(FeedMenuSettings.Stored(starred = "DISCOVERY")))
        // A full list of ten others: Following takes the last one's place.
        val ten = "BY_PERSON,DISCOVERY,GLOBAL,HASHTAGS,POPULAR,CATCH_UP,UNDERRATED,MEDIA,RELAYS,LIVE"
        assertEquals(
            listOf(
                FeedMode.FOLLOWING, FeedMode.BY_PERSON, FeedMode.DISCOVERY, FeedMode.GLOBAL, FeedMode.HASHTAGS,
                FeedMode.POPULAR, FeedMode.CATCH_UP, FeedMode.UNDERRATED, FeedMode.MEDIA, FeedMode.RELAYS,
            ),
            modes(FeedMenuSettings.Stored(starred = ten)),
        )
        // Moved down the order, it keeps its place there and still counts.
        val moved = modes(FeedMenuSettings.Stored(
            order = "MUSIC,LIVE,POLLS,MEDIA,REELS,ARTICLES,RECIPES,MARKETPLACE,RELAYS,GLOBAL,FOLLOWING",
            starred = "MUSIC,LIVE,POLLS,MEDIA,REELS,ARTICLES,RECIPES,MARKETPLACE,RELAYS,GLOBAL",
        ))
        assertEquals(
            listOf(
                FeedMode.MUSIC, FeedMode.LIVE, FeedMode.POLLS, FeedMode.MEDIA, FeedMode.REELS,
                FeedMode.ARTICLES, FeedMode.RECIPES, FeedMode.MARKETPLACE, FeedMode.RELAYS, FeedMode.FOLLOWING,
            ),
            moved,
        )
    }

    @Test
    fun anOldPickerWithFollowingMovedDownKeepsIt() {
        val stored = FeedMenuSettings.Stored(order = "MUSIC,LIVE,POLLS,MEDIA,REELS,ARTICLES,RECIPES,MARKETPLACE,RELAYS,GLOBAL,FOLLOWING")
        val shown = modes(stored)
        assertEquals(10, shown.size)
        assertEquals(FeedMode.FOLLOWING, shown.last())
    }

    @Test
    fun followingsStarCannotBeTurnedOff() {
        val six = FeedMenuSettings.DEFAULT_STARRED.toSet()
        assertEquals(six, FeedMenuStars.toggle(six, FeedMode.FOLLOWING))
        assertEquals(setOf(FeedMode.FOLLOWING), FeedMenuStars.toggle(emptySet(), FeedMode.FOLLOWING))
    }

    @Test
    fun aStoredListOverTheCapShowsOnlyTen() {
        assertEquals(10, FeedMenuSettings.MAX_STARRED)
        val stored = FeedMenuSettings.Stored(starred = FeedMode.entries.joinToString(",") { it.name })
        assertEquals(FeedMode.entries.take(10), modes(stored))
        assertEquals(FeedMode.FOLLOWING, FeedMode.entries.first())
    }

    @Test
    fun aRemovedFeedInTheStarredListIsDropped() {
        assertEquals(listOf(FeedMode.FOLLOWING, FeedMode.LIVE), modes(FeedMenuSettings.Stored(starred = "GONE_FEED,LIVE")))
    }

    @Test
    fun anEleventhStarIsRefused() {
        val ten = FeedMode.entries.take(10).toSet()
        assertNull(FeedMenuStars.toggle(ten, FeedMode.LIVE))
        assertEquals(ten - FeedMode.MEDIA, FeedMenuStars.toggle(ten, FeedMode.MEDIA))
        assertEquals(ten - FeedMode.MEDIA + FeedMode.LIVE, FeedMenuStars.toggle(ten - FeedMode.MEDIA, FeedMode.LIVE))
        // Seven to ten now fit: the six defaults take four more.
        var stars = FeedMenuSettings.DEFAULT_STARRED.toSet()
        for (mode in listOf(FeedMode.CATCH_UP, FeedMode.GLOBAL, FeedMode.HASHTAGS, FeedMode.POLLS)) {
            stars = FeedMenuStars.toggle(stars, mode) ?: error("$mode refused at ${stars.size}")
        }
        assertEquals(10, stars.size)
        assertNull(FeedMenuStars.toggle(stars, FeedMode.MUSIC))
    }

    @Test
    fun byPersonStarsAndUnstarsLikeAnyFeed() {
        // Under More feeds by default, starrable there, and the pickers list it once starred.
        val defaults = FeedMenuSettings.DEFAULT_STARRED.toSet()
        val withIt = FeedMenuStars.toggle(defaults, FeedMode.BY_PERSON)
        assertEquals(defaults + FeedMode.BY_PERSON, withIt)
        assertEquals(defaults, FeedMenuStars.toggle(withIt!!, FeedMode.BY_PERSON))
        assertEquals(
            listOf(FeedMode.FOLLOWING, FeedMode.BY_PERSON, FeedMode.LIVE),
            modes(FeedMenuSettings.Stored(starred = "LIVE,BY_PERSON")),
        )
        assertEquals(listOf(FeedMode.FOLLOWING, FeedMode.LIVE), modes(FeedMenuSettings.Stored(starred = "LIVE")))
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
