package com.nostrvault.ui.screens.feed

import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import com.nostrvault.data.model.FeedMode
import com.nostrvault.data.model.groups.GroupsFeedPost
import com.nostrvault.ui.navigation.Screen
import com.nostrvault.ui.screens.ModeComposerKind

/**
 * What a post started on the Feed tab does. The Post button and the folded
 * bar's pencil ([FeedPencil]) both go by [of], so a post started in Groups or
 * Relays can't go further by one than by the other.
 */
sealed interface FeedPostTo {
    /** An ordinary feed: the composer it writes with, null for a plain note. */
    data class Usual(val composer: ModeComposerKind?) : FeedPostTo

    /** To these relays alone. */
    data class Only(val relays: List<String>) : FeedPostTo

    /** Relays with nothing picked: pick first. Never the usual relays. */
    data object PickFirst : FeedPostTo

    /** A group relay on Never Connect, or your groups aren't known yet: no Post button, no pencil. */
    data object Nowhere : FeedPostTo

    companion object {
        fun of(mode: FeedMode, picked: List<String>, groups: GroupsFeedPost): FeedPostTo = when (mode) {
            FeedMode.RELAYS -> if (picked.isEmpty()) PickFirst else Only(picked)
            FeedMode.GROUPS -> when (groups) {
                is GroupsFeedPost.Only -> Only(listOf(groups.relay))
                GroupsFeedPost.Nowhere -> Nowhere
                GroupsFeedPost.AsUsual -> Usual(null)
            }
            else -> Usual(composerOf(mode))
        }

        /** A diVine in diVines, an article in Articles, a recipe in Recipes, a note everywhere else. */
        fun composerOf(mode: FeedMode): ModeComposerKind? = when (mode) {
            FeedMode.REELS -> ModeComposerKind.DIVINE
            FeedMode.ARTICLES -> ModeComposerKind.ARTICLE
            FeedMode.RECIPES -> ModeComposerKind.RECIPE
            FeedMode.MARKETPLACE -> ModeComposerKind.LISTING
            FeedMode.POLLS -> ModeComposerKind.POLL
            else -> null
        }
    }
}

/**
 * The folded bar's pencil. The bar is outside the feed screen, so the feed
 * hands it the Post button's own action; null while that has nowhere to post.
 */
object FeedPencil {
    var post by mutableStateOf<(() -> Unit)?>(null)

    /** The pencil on [route]; null hides it. On the Feed tab it is never the plain [compose]. */
    fun action(route: String?, canSign: Boolean, post: (() -> Unit)?, compose: () -> Unit): (() -> Unit)? = when {
        !canSign -> null
        route == Screen.Feed.route -> post
        else -> compose
    }
}

/** Hands the pencil [post] while the feed is up and [shown] says there is somewhere to post. */
@Composable
fun FeedPencilEffect(shown: Boolean, post: () -> Unit) {
    val latest by rememberUpdatedState(post)
    DisposableEffect(shown) {
        val mine: () -> Unit = { latest() }
        FeedPencil.post = if (shown) mine else null
        onDispose { if (FeedPencil.post === mine) FeedPencil.post = null }
    }
}
