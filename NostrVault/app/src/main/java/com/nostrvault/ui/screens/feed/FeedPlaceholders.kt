package com.nostrvault.ui.screens.feed

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.FeedMode
import com.nostrvault.service.LiveFeedService
import com.nostrvault.ui.theme.*

// ── Empty state ──────────────────────────────────────────────────

// iOS FeedView empty state: thin gradient icon, bold title, monospaced
// subtitle, and a full-width gradient "Refresh Feed" button.
/**
 * iOS's empty states for the feeds with a Following / Global choice. Recipes,
 * Marketplace and Live: from your follows, with a Show Global button;
 * otherwise what came back, with Try again; and "Could not reach any relay"
 * when no relay answered ([loadFailed]). Articles and Media just say which
 * side came back empty, with no button.
 */
internal data class ScopedEmptyText(
    val title: String,
    val subtitle: String,
    /** The button's label, or null for none. */
    val action: String?,
    val showsGlobal: Boolean,
    /** Draw the no-connection icon rather than the feed's own. */
    val noConnection: Boolean = false,
)

internal fun scopedEmptyText(
    mode: FeedMode,
    scopeFollowing: Boolean,
    loadFailed: Boolean = false,
    /** Live, Following: the account follows nobody, so nothing was asked. */
    liveFollowSetIsEmpty: Boolean = false,
    /** Live, Global: who the last load let in (LiveFeedService.globalGate). */
    liveGate: LiveFeedService.GlobalGate? = null,
): ScopedEmptyText? {
    // Before the connection check: with no follows, nothing was asked.
    if (mode == FeedMode.LIVE && scopeFollowing && liveFollowSetIsEmpty) {
        return ScopedEmptyText(
            "Nobody you follow is live",
            "You don't follow anyone yet. Global shows everyone who is streaming.",
            "Show Global streams", true,
        )
    }
    // These feeds come from other people's relays; with none answering, an
    // empty grid is not "nothing posted" (iOS RecipeFeedService.loadFailed).
    val needsConnection = when (mode) {
        FeedMode.RECIPES -> "Recipes"
        FeedMode.MARKETPLACE -> "Listings"
        FeedMode.LIVE -> "Live streams"
        else -> null
    }
    if (loadFailed && needsConnection != null) {
        return ScopedEmptyText(
            "Could not reach any relay",
            "$needsConnection come from other people's relays, so this one needs a connection.",
            "Try again", false, noConnection = true,
        )
    }
    return when (mode) {
        FeedMode.RECIPES -> if (scopeFollowing) ScopedEmptyText(
            "No recipes from your follows",
            "Nobody you follow has posted a recipe. Switch to Global to see everyone's.",
            "Show Global recipes", true,
        ) else ScopedEmptyText("No recipes found", "Nothing tagged zapcooking or nostrcooking came back.", "Try again", false)
        FeedMode.MARKETPLACE -> if (scopeFollowing) ScopedEmptyText(
            "No listings from your follows",
            "Nobody you follow is selling anything. Switch to Global to see every listing.",
            "Show Global listings", true,
        ) else ScopedEmptyText("No listings found", "No products, auctions or classifieds with a photo came back.", "Try again", false)
        // iOS LiveChat.emptyLiveText. Says who was asked, never blames Nostr.
        FeedMode.LIVE -> when {
            scopeFollowing -> ScopedEmptyText(
                "Nobody you follow is live",
                "Switch to Global to see who else is streaming.",
                "Show Global streams", true,
            )
            liveGate is LiveFeedService.GlobalGate.Trusted && liveGate.pubkeys.isEmpty() -> ScopedEmptyText(
                "Building your web of trust",
                "Streams from people in your network show here once it's ready.",
                "Try again", false,
            )
            liveGate is LiveFeedService.GlobalGate.Trusted -> ScopedEmptyText(
                "Nobody in your network is live",
                "Nobody in your web of trust is streaming right now.",
                "Try again", false,
            )
            else -> ScopedEmptyText(
                "Nothing live right now",
                "Nobody is streaming right now. Check back later.",
                "Try again", false,
            )
        }
        // iOS FeedView.emptyArticlesStateView.
        FeedMode.ARTICLES -> ScopedEmptyText(
            "No articles yet",
            if (scopeFollowing) "Long-form posts from people you follow show up here. Nothing to read yet."
            else "Long-form posts from across Nostr show up here. Nothing to read yet.",
            null, false,
        )
        // iOS FeedView.mediaGridView (feed.media.empty.*).
        FeedMode.MEDIA -> ScopedEmptyText(
            "No Media Found",
            if (scopeFollowing) "Your followers haven't shared any media yet."
            else "No global media found on connected relays.",
            null, false,
        )
        else -> null
    }
}

@Composable
internal fun ScopedEmptyPlaceholder(
    mode: FeedMode,
    scopeFollowing: Boolean,
    onRefresh: () -> Unit,
    onShowGlobal: () -> Unit,
    subtitleOverride: String? = null,
    loadFailed: Boolean = false,
    liveFollowSetIsEmpty: Boolean = false,
    liveGate: LiveFeedService.GlobalGate? = null,
) {
    val text = scopedEmptyText(mode, scopeFollowing, loadFailed, liveFollowSetIsEmpty, liveGate)
    if (text == null) {
        EmptyFeedPlaceholder(mode, onRefresh = onRefresh, subtitleOverride = subtitleOverride)
        return
    }
    EmptyFeedPlaceholder(
        mode,
        onRefresh = when {
            text.action == null -> null
            text.showsGlobal -> onShowGlobal
            else -> onRefresh
        },
        // A failed load says why, whatever the caller would have said.
        subtitleOverride = if (text.noConnection) text.subtitle else subtitleOverride ?: text.subtitle,
        titleOverride = text.title,
        actionLabel = text.action ?: "",
        iconOverride = if (text.noConnection) NostrVaultIcons.NoConnection else null,
    )
}

/**
 * The feed's first load, before any note is in: five shimmer rows shaped like
 * note cards (iOS `FeedNoteSkeletonRow`). Read out as one "Loading feed".
 */
@Composable
internal fun FeedLoadingSkeleton() {
    com.nostrvault.ui.components.SkeletonFeed(
        count = 5,
        modifier = Modifier
            .fillMaxSize()
            .semantics(mergeDescendants = true) { contentDescription = "Loading feed" },
    )
}

/**
 * iOS emptyStateView while the relay boots: a spinner, "Relay Starting...",
 * and what the relay is doing right now, else "Initializing relay".
 */
@Composable
internal fun RelayStartingPlaceholder(bootStatus: String) {
    val colors = LocalNostrVaultColors.current
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
        modifier = Modifier
            .fillMaxSize()
            .padding(horizontal = 24.dp)
            .semantics(mergeDescendants = true) {},
    ) {
        CircularProgressIndicator(color = colors.primary)
        Spacer(Modifier.height(16.dp))
        Text(
            text = "Relay Starting...",
            color = PrimaryText,
            fontSize = 22.sp,
            fontWeight = FontWeight.Bold,
            letterSpacing = 0.2.sp,
        )
        Spacer(Modifier.height(12.dp))
        Text(
            text = bootStatus.ifEmpty { "Initializing relay" },
            color = SecondaryText,
            fontSize = 13.sp,
            fontFamily = FontFamily.Monospace,
            letterSpacing = 0.3.sp,
            textAlign = TextAlign.Center,
        )
    }
}

@Composable
internal fun ImportingFeedPlaceholder(statusMessage: String) {
    val colors = LocalNostrVaultColors.current
    val stage = com.nostrvault.setup.ImportTourStage.from(statusMessage, completed = false).text
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(16.dp, Alignment.CenterVertically),
        modifier = Modifier
            .fillMaxSize()
            .padding(32.dp)
            .semantics(mergeDescendants = true) {},
    ) {
        CircularProgressIndicator(color = colors.primary)
        Text(
            text = "Your feed fills in as your notes come home",
            color = PrimaryText,
            fontSize = 20.sp,
            fontWeight = FontWeight.Bold,
            textAlign = TextAlign.Center,
        )
        Text(
            text = stage,
            color = SecondaryText,
            fontSize = 13.sp,
            textAlign = TextAlign.Center,
        )
    }
}

@Composable
internal fun EmptyFeedPlaceholder(
    mode: FeedMode,
    onRefresh: (() -> Unit)? = null,
    /// Overrides the per-mode subtitle. Discovery uses it to say which of the
    /// two reasons its feed is empty — see the call site in FeedScreen.
    subtitleOverride: String? = null,
    titleOverride: String? = null,
    /** What the button under the text says; it runs [onRefresh]. */
    actionLabel: String = "Refresh Feed",
    /** Replaces the feed's own icon: "Could not reach any relay" draws no-connection. */
    iconOverride: androidx.compose.ui.graphics.vector.ImageVector? = null,
    /** The button's icon. */
    actionIcon: ImageVector = NostrVaultIcons.Refresh,
    /** The button's work is under way: a spinner in place of its icon, and no tap. */
    actionBusy: Boolean = false,
) {
    val colors = LocalNostrVaultColors.current
    val gradient = Brush.linearGradient(listOf(colors.primary, colors.primaryLight))
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .fillMaxSize()
            .padding(horizontal = 24.dp),
    ) {
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            Icon(
                imageVector = iconOverride ?: when (mode) {
                    FeedMode.FOLLOWING -> NostrVaultIcons.PersonAdd
                    FeedMode.DISCOVERY -> NostrVaultIcons.GlobeOutline
                    FeedMode.GLOBAL -> NostrVaultIcons.Globe
                    FeedMode.POPULAR -> NostrVaultIcons.BarChart
                    FeedMode.CATCH_UP -> NostrVaultIcons.CatchUp
                    FeedMode.UNDERRATED -> NostrVaultIcons.Underrated
                    FeedMode.MEDIA -> NostrVaultIcons.Media
                    FeedMode.ARTICLES -> NostrVaultIcons.Articles
                    FeedMode.RECIPES -> NostrVaultIcons.Recipes
                    FeedMode.POLLS -> NostrVaultIcons.Polls
                    FeedMode.LIVE -> NostrVaultIcons.Live
                    FeedMode.MARKETPLACE -> NostrVaultIcons.Marketplace
                    FeedMode.REELS -> NostrVaultIcons.Reels
                    FeedMode.MUSIC -> NostrVaultIcons.Music
                    FeedMode.HASHTAGS -> NostrVaultIcons.TagIcon
                    FeedMode.RELAYS -> NostrVaultIcons.Relay
                    FeedMode.GROUPS -> NostrVaultIcons.Groups
                    FeedMode.BY_PERSON -> NostrVaultIcons.Profile
                },
                contentDescription = null,
                tint = colors.primaryLight,
                modifier = Modifier.size(56.dp),
            )
            Spacer(Modifier.height(16.dp))
            Text(
                text = titleOverride ?: when (mode) {
                    FeedMode.FOLLOWING -> "No Following Feed"
                    FeedMode.DISCOVERY -> "No Discovery Feed"
                    FeedMode.GLOBAL -> "No Global Notes Yet"
                    FeedMode.POPULAR -> "No Popular Notes Found"
                    FeedMode.CATCH_UP -> "All Caught Up"
                    FeedMode.UNDERRATED -> com.nostrvault.service.UnderratedEmptyState.NOTHING_TITLE
                    FeedMode.MEDIA -> "No Media Found"
                    FeedMode.ARTICLES -> "No Articles Yet"
                    FeedMode.RECIPES -> "No Recipes Yet"
                    FeedMode.POLLS -> "No polls yet"
                    FeedMode.LIVE -> "Nothing Live"
                    FeedMode.MARKETPLACE -> "No Listings"
                    FeedMode.REELS -> "No Videos Yet"
                    FeedMode.MUSIC -> "No Music"
                    FeedMode.HASHTAGS -> "No Hashtags"
                    FeedMode.RELAYS -> "No posts from these relays yet"
                    FeedMode.GROUPS -> "No groups yet"
                    FeedMode.BY_PERSON -> "No posts from people you follow yet"
                },
                color = PrimaryText,
                fontSize = 22.sp,
                fontWeight = FontWeight.Bold,
                letterSpacing = 0.2.sp,
            )
            Spacer(Modifier.height(12.dp))
            Text(
                text = subtitleOverride ?: when (mode) {
                    FeedMode.FOLLOWING -> "Follow npubs on Nostr to see their posts here"
                    FeedMode.DISCOVERY -> "Follow more people on Nostr to build your extended network"
                    FeedMode.GLOBAL -> "Waiting for notes from your feed relays"
                    FeedMode.POPULAR -> "Not enough engagement data from relays.\nCheck back later or try refreshing."
                    FeedMode.CATCH_UP -> "Nobody you follow has posted in the last two weeks"
                    FeedMode.UNDERRATED -> com.nostrvault.service.UnderratedEmptyState.NOTHING_SUBTITLE
                    FeedMode.MEDIA -> "Photos and videos from your feed show up here"
                    FeedMode.ARTICLES -> "Long-form posts in your vault show up here"
                    FeedMode.RECIPES -> "Recipes from zap.cooking show up here"
                    FeedMode.POLLS -> "Polls from people you follow show up here"
                    FeedMode.LIVE -> "Streams that are running right now show up here"
                    FeedMode.MARKETPLACE -> "Items for sale on Nostr show up here"
                    FeedMode.REELS -> "Videos from your feed show up here"
                    FeedMode.MUSIC -> "Songs from Wavlake show up here"
                    FeedMode.HASHTAGS -> "Posts in the hashtags you follow show up here"
                    FeedMode.RELAYS -> "Posts from the relays you picked show up here"
                    FeedMode.GROUPS -> "What your groups' relays have shows up here"
                    FeedMode.BY_PERSON -> "People show here once their posts reach your Following feed."
                },
                color = SecondaryText,
                fontSize = 13.sp,
                fontFamily = FontFamily.Monospace,
                letterSpacing = 0.3.sp,
                textAlign = TextAlign.Center,
            )
            if (onRefresh != null) {
                Spacer(Modifier.height(40.dp))
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    modifier = Modifier
                        .fillMaxWidth()
                        .background(gradient, RoundedCornerShape(10.dp))
                        .clickable(enabled = !actionBusy, onClick = onRefresh)
                        .padding(vertical = 14.dp),
                ) {
                    Spacer(Modifier.weight(1f))
                    if (actionBusy) {
                        CircularProgressIndicator(color = Color.Black, strokeWidth = 2.dp, modifier = Modifier.size(16.dp))
                    } else {
                        Icon(
                            imageVector = actionIcon,
                            contentDescription = null,
                            tint = Color.Black,
                            modifier = Modifier.size(16.dp),
                        )
                    }
                    Text(
                        text = actionLabel,
                        color = Color.Black,
                        fontSize = 14.sp,
                        fontWeight = FontWeight.SemiBold,
                    )
                    Spacer(Modifier.weight(1f))
                }
            }
        }
    }
}

/**
 * Underrated's empty screen (UnderratedEmptyState, iOS UnderratedEmptyAction): iOS's "Nothing underrated yet" and Refresh Feed, or for
 * a follows-only web "Underrated needs your wider web" and Build your wider network, which runs the Vault's
 * wider_network job and shows it running.
 */
@Composable
internal fun UnderratedEmptyPlaceholder(
    reason: com.nostrvault.service.UnderratedEmptyReason?,
    building: Boolean,
    onRefresh: () -> Unit,
    onBuildWiderNetwork: () -> Unit,
) {
    val state = com.nostrvault.service.UnderratedEmptyState.of(reason, building)
    when (state.action) {
        com.nostrvault.service.UnderratedEmptyState.Action.REFRESH_FEED -> EmptyFeedPlaceholder(
            FeedMode.UNDERRATED,
            onRefresh = onRefresh,
            titleOverride = state.title,
            subtitleOverride = state.subtitle,
        )
        com.nostrvault.service.UnderratedEmptyState.Action.BUILD_WIDER_NETWORK -> EmptyFeedPlaceholder(
            FeedMode.UNDERRATED,
            onRefresh = onBuildWiderNetwork,
            titleOverride = state.title,
            subtitleOverride = state.subtitle,
            actionLabel = com.nostrvault.service.UnderratedEmptyState.BUILD_TITLE,
            actionIcon = NostrVaultIcons.Globe,
        )
        com.nostrvault.service.UnderratedEmptyState.Action.BUILDING_WIDER_NETWORK -> EmptyFeedPlaceholder(
            FeedMode.UNDERRATED,
            onRefresh = {},
            titleOverride = state.title,
            subtitleOverride = state.subtitle,
            actionLabel = com.nostrvault.service.UnderratedEmptyState.BUILDING_TITLE,
            actionBusy = true,
        )
    }
}
