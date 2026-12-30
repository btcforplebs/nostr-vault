package com.nostrvault.ui.screens.feed

import com.nostrvault.data.model.FeedMode
import com.nostrvault.data.model.groups.GroupsFeedPost
import com.nostrvault.ui.navigation.Screen
import com.nostrvault.ui.screens.ModeComposerKind
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/** The Post button and the folded bar's pencil: in Groups and Relays, never to all your relays (Tron, 2026-12-30). */
class FeedPostToTest {
    private val a = "wss://a.example.com"
    private val b = "wss://b.example.com"

    private fun of(mode: FeedMode, picked: List<String> = listOf(a), groups: GroupsFeedPost = GroupsFeedPost.Only(b)) =
        FeedPostTo.of(mode, picked, groups)

    @Test
    fun `Groups posts to the relay on screen alone`() =
        assertEquals(FeedPostTo.Only(listOf(b)), of(FeedMode.GROUPS))

    @Test
    fun `Groups on Never Connect posts nowhere`() =
        assertEquals(FeedPostTo.Nowhere, of(FeedMode.GROUPS, groups = GroupsFeedPost.Nowhere))

    @Test
    fun `Groups without a group relay is a feed like any other`() =
        assertEquals(FeedPostTo.Usual(null), of(FeedMode.GROUPS, groups = GroupsFeedPost.AsUsual))

    @Test
    fun `Relays posts to the picked relays, and with nothing picked asks first`() {
        assertEquals(FeedPostTo.Only(listOf(a, b)), of(FeedMode.RELAYS, picked = listOf(a, b)))
        assertEquals(FeedPostTo.PickFirst, of(FeedMode.RELAYS, picked = emptyList()))
    }

    @Test
    fun `an ordinary feed posts as usual, whatever Groups and Relays have open`() {
        assertEquals(FeedPostTo.Usual(null), of(FeedMode.FOLLOWING))
        assertEquals(FeedPostTo.Usual(null), of(FeedMode.FOLLOWING, picked = emptyList(), groups = GroupsFeedPost.Nowhere))
        assertEquals(FeedPostTo.Usual(ModeComposerKind.ARTICLE), of(FeedMode.ARTICLES))
        assertEquals(FeedPostTo.Usual(ModeComposerKind.POLL), of(FeedMode.POLLS))
    }

    @Test
    fun `on the Feed tab the pencil is the Post button's action or nothing`() {
        val post = {}
        val compose = { error("the plain composer") }
        assertSame(post, FeedPencil.action(Screen.Feed.route, true, post, compose))
        assertNull(FeedPencil.action(Screen.Feed.route, true, null, compose))
        assertNull(FeedPencil.action(Screen.Feed.route, false, post, compose))
        assertSame(compose, FeedPencil.action(Screen.Profile.route, true, null, compose))
    }

    @Test
    fun `the bar and the Post button are wired to the one rule`() {
        val main = "src/main/java/com/nostrvault/ui"
        val nav = File("$main/navigation/NavGraph.kt").readText()
        val feed = File("$main/screens/feed/FeedScreen.kt").readText()
        assertTrue(nav.contains(".FeedPencil.action(currentRoute, canSign, "))
        assertEquals("one plain composer for the bar", 1, nav.split("FeedPencil.action(").size - 1)
        assertTrue(feed.contains("FeedPencilEffect(shown = canPostHere, post = postAction)"))
        assertTrue(feed.contains("if (canSign && canPostHere) FeedPostButton("))
        assertFalse("a second rule in the feed", feed.contains("GroupsFeedPost.Only"))
    }
}
