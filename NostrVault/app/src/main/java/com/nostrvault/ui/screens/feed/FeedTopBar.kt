package com.nostrvault.ui.screens.feed

import com.nostrvault.tutorials.tutorialAnchor
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.*
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.flow.first
import com.nostrvault.data.model.FeedLayoutMode
import com.nostrvault.data.model.FeedMenuSettings
import com.nostrvault.data.model.FeedMode
import com.nostrvault.data.model.PopularFilter
import com.nostrvault.ui.components.ChromeDropdownMenu
import com.nostrvault.ui.components.GlassPill
import com.nostrvault.ui.components.chromeFold
import com.nostrvault.ui.components.chromeReveal
import com.nostrvault.ui.components.FoldBlocked
import com.nostrvault.ui.components.rememberChromeFolded
import com.nostrvault.ui.theme.*
import com.nostrvault.service.FeedLanguage

// ── Top bar ──────────────────────────────────────────────────────

@Composable
internal fun FeedTopBar(
    feedMode: FeedMode,
    connectionStatus: String,
    layoutMode: FeedLayoutMode,
    /** The feed can switch to Threaded View; feeds that cannot get no layout button. */
    canThread: Boolean,
    autoLoad: Boolean,
    showReposts: Boolean,
    showReplies: Boolean,
    popularFilter: PopularFilter,
    showEngagementStats: Boolean,
    globalShowsEveryone: Boolean,
    globalFeedLanguages: List<String>,
    onToggleTrustScope: () -> Unit,
    onSetGlobalLanguages: (List<String>) -> Unit,
    /** The current feed's Following / Global choice; false = Following. */
    scopeGlobal: Boolean,
    onScopeFollowing: () -> Unit,
    onScopeGlobal: () -> Unit,
    /** The Polls feed's Open / Closed / All filter. */
    pollStatus: com.nostrvault.data.model.PollStatusFilter,
    onSetPollStatus: (com.nostrvault.data.model.PollStatusFilter) -> Unit,
    onModeChange: (FeedMode) -> Unit,
    onCycleLayoutMode: () -> Unit,
    onToggleAutoLoad: () -> Unit,
    onToggleReposts: () -> Unit,
    onToggleReplies: () -> Unit,
    onSetPopularFilter: (PopularFilter) -> Unit,
    onToggleEngagementStats: () -> Unit,
    onEditFeeds: () -> Unit,
    onOpenDashboard: () -> Unit,
    /** Posts are waiting and the floating "New Posts" button is up. */
    newPostsCount: Int,
    onLoadNewPosts: () -> Unit,
    /** The count is posts already in above the reader (FeedStayPut), not ones waiting. */
    newPostsAbove: Boolean = false,
    /** The Relays feed's chip (RelaysChip), shown in its filter slot. */
    relaysChip: (@Composable () -> Unit)? = null,
    /** The Groups feed's relay and Chats (GroupsFeedBar), in the same slot; null with no group relay. */
    groupsBar: (@Composable () -> Unit)? = null,
    /** diVines is on Classic: Following / Global show unpicked. */
    reelsClassic: Boolean = false,
    /** diVines' Classic button and search (ReelsClassicButtons), after Following / Global. */
    reelsChip: (@Composable () -> Unit)? = null,
) {
    val colors = LocalNostrVaultColors.current
    var feedModeExpanded by remember { mutableStateOf(false) }
    // The starred feeds, in the reader's order (More feeds stars them).
    val menuStored by FeedMenuSettings.stored.collectAsState()
    val menuModes = remember(menuStored) { FeedMenuSettings.menuModes(menuStored) }

    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .statusBarsPadding()
            .padding(horizontal = 12.dp, vertical = 8.dp)
            // The list's top padding is this bar's height; holding it while
            // the pills fold keeps the feed from jumping under your thumb.
            .heightIn(min = 48.dp),
    ) {
        // ── Leading pill: one tap target. The icon names the current feed;
        // tapping anywhere on the pill opens the feed list, with Dashboard at the bottom of it
        // (the old separate dot opened the dashboard, and sat so close to the
        // feed menu that it was easy to hit by mistake). Folded, only the
        // icon is left, and it opens the same list.
        // No arrangement spacing: each folding piece carries its own gap, so the
        // folded pill closes into a circle around what it keeps.
        Box {
            GlassPill(
                horizontalArrangement = Arrangement.Start,
                modifier = Modifier
                    .tutorialAnchor(com.nostrvault.tutorials.TutorialContent.FEED_PICKER)
                    .clip(CircleShape)
                    .clickable(onClickLabel = "Switch feeds") { feedModeExpanded = true }
                    .semantics { contentDescription = "Feed: ${feedMode.displayName}, $connectionStatus" },
            ) {
                Box(
                    modifier = Modifier.size(30.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        imageVector = feedMode.icon,
                        contentDescription = null,
                        tint = PrimaryText,
                        modifier = Modifier.size(18.dp),
                    )
                }

                Box(Modifier.chromeFold(leadingGap = 6.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(
                            text = feedMode.displayName,
                            color = PrimaryText,
                            fontSize = 17.sp,
                            fontWeight = FontWeight.Bold,
                            maxLines = 1,
                        )
                        Spacer(Modifier.width(2.dp))
                        Icon(
                            imageVector = NostrVaultIcons.ChevronDown,
                            contentDescription = null,
                            tint = PrimaryText,
                            modifier = Modifier.size(16.dp),
                        )
                        Spacer(Modifier.width(6.dp))
                    }
                }
            }

            FeedPickerMenu(
                expanded = feedModeExpanded,
                onDismiss = { feedModeExpanded = false },
                modes = menuModes,
                current = feedMode,
                onPick = onModeChange,
                onOpenDashboard = onOpenDashboard,
                onMoreFeeds = onEditFeeds,
            )
        }

        // Folded, the floating "New Posts" button becomes a small pill centred
        // in this row, between the two circles (iOS `foldedNewPostsPill`).
        Box(Modifier.weight(1f), contentAlignment = Alignment.Center) {
            if (newPostsCount > 0) FoldBlocked(whenFolded = false, modifier = Modifier.chromeReveal()) {
                NewPostsPill(
                    count = newPostsCount,
                    label = if (newPostsAbove) FeedStayPut.aboveLabel(newPostsCount) else "$newPostsCount New Posts",
                    compact = true,
                    onClick = onLoadNewPosts,
                )
            }
        }

        // ── Trailing pill: layout toggle + mode-dependent filters.
        // Feeds that cannot thread have no layout button, so folded there
        // leaves nothing to show.
        // The fold is read only on those feeds: elsewhere its flip never recomposes
        // this bar (the pieces fold in layout, and FoldBlocked takes the taps).
        val folded = rememberChromeFolded()
        AnimatedVisibility(
            // By person has no layout button, only the Reposts toggle (#3977).
            visible = !(!canThread && folded.value) && !(feedMode == FeedMode.GROUPS && groupsBar == null),
            enter = fadeIn(Motion.chrome()),
            exit = fadeOut(Motion.chrome()),
        ) { GlassPill(
            horizontalArrangement = Arrangement.Start,
            // A long relay name takes all the room there is: never up to the first pill.
            modifier = (if (feedMode == FeedMode.GROUPS) Modifier.padding(start = 8.dp) else Modifier)
                .tutorialAnchor(com.nostrvault.tutorials.TutorialContent.FEED_TOOLBAR),
        ) {
            // Layout toggle: expanded <-> threaded. Feeds that cannot thread
            // (grids, card lists, Reels) stay expanded and get no button.
            if (canThread) IconButton(onClick = onCycleLayoutMode, modifier = Modifier.size(40.dp)) {
                val icon = when (layoutMode) {
                    FeedLayoutMode.EXPANDED -> NostrVaultIcons.ExpandedView
                    FeedLayoutMode.THREADED -> NostrVaultIcons.ThreadedView
                }
                Icon(
                    imageVector = icon,
                    contentDescription = layoutMode.displayName,
                    tint = if (layoutMode != FeedLayoutMode.EXPANDED) colors.primary else SecondaryText,
                    modifier = Modifier.size(25.dp),
                )
            }

            // Mode-dependent filter buttons. Articles and the other non-note
            // feeds get only Following / Global and the shield: reposts,
            // replies and auto-load are all about kind-1 traffic.
            FoldBlocked(whenFolded = true, modifier = Modifier.chromeFold(leadingGap = 4.dp)) { Row(verticalAlignment = Alignment.CenterVertically) { when (feedMode) {
                FeedMode.MUSIC -> com.nostrvault.ui.screens.audio.AudioToolbarButtons()
                // The hashtag sheet's rule: follows, then your Web of Trust or everyone.
                FeedMode.HASHTAGS -> TrustScopeButton(everyone = globalShowsEveryone, onClick = onToggleTrustScope)
                // By person: Following's notes grouped, so Following's Reposts toggle (#3977).
                FeedMode.BY_PERSON -> RepostsToggleButton(isOn = showReposts, onToggle = onToggleReposts)
                // The picked relays, then Global's trust shield (Logen Q2).
                FeedMode.RELAYS -> {
                    relaysChip?.invoke()
                    TrustScopeButton(everyone = globalShowsEveryone, onClick = onToggleTrustScope)
                }
                // One group relay, and its chats.
                FeedMode.GROUPS -> groupsBar?.invoke()
                // One rule for every feed with the choice: Following, Global
                // (your Web of Trust, no warning), and the shield for Everyone.
                FeedMode.ARTICLES, FeedMode.RECIPES, FeedMode.LIVE, FeedMode.MARKETPLACE -> {
                    ScopeButtons(scopeGlobal, onScopeFollowing, onScopeGlobal)
                    if (scopeGlobal) TrustScopeButton(everyone = globalShowsEveryone, onClick = onToggleTrustScope)
                }
                // diVines adds Classic, the archived Vines (no trust shield there).
                FeedMode.REELS -> {
                    ScopeButtons(scopeGlobal, onScopeFollowing, onScopeGlobal, unpicked = reelsClassic)
                    if (scopeGlobal && !reelsClassic) TrustScopeButton(everyone = globalShowsEveryone, onClick = onToggleTrustScope)
                    reelsChip?.invoke()
                }
                // Polls is a view of the note list, so auto-load applies (iOS
                // keeps it next to the Open / Closed / All filter).
                FeedMode.POLLS -> {
                    ScopeButtons(scopeGlobal, onScopeFollowing, onScopeGlobal)
                    if (scopeGlobal) TrustScopeButton(everyone = globalShowsEveryone, onClick = onToggleTrustScope)
                    PollStatusFilterButton(selected = pollStatus, onChange = onSetPollStatus)
                    IconButton(onClick = onToggleAutoLoad, modifier = Modifier.size(32.dp)) {
                        Icon(
                            imageVector = if (autoLoad) NostrVaultIcons.AutoLoad else NostrVaultIcons.AutoLoadOff,
                            contentDescription = "Auto-load",
                            tint = if (autoLoad) colors.primary else SecondaryText,
                            modifier = Modifier.size(18.dp),
                        )
                    }
                }
                FeedMode.FOLLOWING, FeedMode.DISCOVERY, FeedMode.GLOBAL -> {
                    if (feedMode == FeedMode.GLOBAL) {
                        // Who Global shows, and in which languages (iOS #128/#133).
                        TrustScopeButton(everyone = globalShowsEveryone, onClick = onToggleTrustScope)
                        LanguageFilterButton(selected = globalFeedLanguages, onChange = onSetGlobalLanguages)
                    }
                    // Auto-load posts
                    IconButton(onClick = onToggleAutoLoad, modifier = Modifier.size(32.dp)) {
                        Icon(
                            imageVector = if (autoLoad) NostrVaultIcons.AutoLoad else NostrVaultIcons.AutoLoadOff,
                            contentDescription = "Auto-load",
                            tint = if (autoLoad) colors.primary else SecondaryText,
                            modifier = Modifier.size(18.dp),
                        )
                    }
                    // Show reposts: tinted circle on, struck through off (#3977).
                    RepostsToggleButton(isOn = showReposts, onToggle = onToggleReposts)
                    // Show replies. Not on Global, where iOS has no Replies
                    // button either (#230): Global is the top-level firehose.
                    if (feedMode != FeedMode.GLOBAL) {
                        IconButton(onClick = onToggleReplies, modifier = Modifier.size(32.dp)) {
                            Icon(
                                imageVector = NostrVaultIcons.Chat,
                                contentDescription = "Replies",
                                tint = if (showReplies) colors.primary else SecondaryText,
                                modifier = Modifier.size(18.dp),
                            )
                        }
                    }
                }
                FeedMode.MEDIA -> {
                    ScopeButtons(scopeGlobal, onScopeFollowing, onScopeGlobal)
                    if (scopeGlobal) TrustScopeButton(everyone = globalShowsEveryone, onClick = onToggleTrustScope)
                }
                FeedMode.POPULAR -> {
                    // Who it ranks: one menu, not two toggles that undo each other.
                    PopularAudienceButton(selected = popularFilter, onSelect = onSetPopularFilter)
                    // The rank line above each post
                    IconButton(
                        onClick = onToggleEngagementStats,
                        modifier = Modifier
                            .size(32.dp)
                            .semantics { stateDescription = if (showEngagementStats) "Shown" else "Hidden" },
                    ) {
                        Icon(
                            imageVector = if (showEngagementStats) NostrVaultIcons.Popular else NostrVaultIcons.PopularOutline,
                            contentDescription = "Ranks",
                            tint = if (showEngagementStats) colors.primary else SecondaryText,
                            modifier = Modifier.size(18.dp),
                        )
                    }
                }
                // The relay picks these; there is nothing to scope.
                FeedMode.CATCH_UP, FeedMode.UNDERRATED -> Unit
            } } }
        } }
    }
}

/**
 * Who Global (and Media's Global) shows: the shield is your Web of Trust, the
 * crossed-out shield (in orange) is everyone: not a globe, which is Global's
 * own button. One button, so the pill keeps its width.
 */
@Composable
private fun TrustScopeButton(everyone: Boolean, onClick: () -> Unit) {
    val colors = LocalNostrVaultColors.current
    IconButton(
        onClick = onClick,
        modifier = Modifier
            .size(32.dp)
            .semantics {
                stateDescription = if (everyone) "Everyone" else "Web of Trust"
            },
    ) {
        Icon(
            imageVector = if (everyone) NostrVaultIcons.TrustOff else NostrVaultIcons.TrustShield,
            contentDescription = if (everyone) {
                "Everyone: unfiltered posts. Tap for your Web of Trust"
            } else {
                "Web of Trust: people you follow and the people they follow. Tap for everyone"
            },
            tint = if (everyone) ZapOrange else colors.primary,
            modifier = Modifier.size(18.dp),
        )
    }
}

/** Name in the Popular audience menu. iOS `PopularFilter.menuTitle`. */
internal val PopularFilter.menuTitle: String
    get() = when (this) {
        PopularFilter.ALL -> "Everyone"
        PopularFilter.FOLLOWS -> "People you follow"
        PopularFilter.NON_FOLLOWS -> "People you don't follow"
    }

private val PopularFilter.icon
    get() = when (this) {
        PopularFilter.ALL -> NostrVaultIcons.PeopleOutline
        PopularFilter.FOLLOWS -> NostrVaultIcons.People
        PopularFilter.NON_FOLLOWS -> NostrVaultIcons.Globe
    }

/**
 * Everyone / People you follow / People you don't follow, as one button in
 * the Popular toolbar. Tinted only while it narrows the feed. iOS PopularAudienceMenu.
 */
@Composable
private fun PopularAudienceButton(selected: PopularFilter, onSelect: (PopularFilter) -> Unit) {
    val colors = LocalNostrVaultColors.current
    var expanded by remember { mutableStateOf(false) }
    Box {
        IconButton(
            onClick = { expanded = true },
            modifier = Modifier
                .size(40.dp)
                .semantics { stateDescription = selected.menuTitle },
        ) {
            Icon(
                imageVector = selected.icon,
                contentDescription = "Popular from",
                tint = if (selected == PopularFilter.ALL) SecondaryText else colors.primary,
                modifier = Modifier.size(18.dp),
            )
        }
        ChromeDropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
            PopularFilter.entries.forEach { filter ->
                DropdownMenuItem(
                    text = { Text(filter.menuTitle) },
                    leadingIcon = {
                        Icon(
                            imageVector = if (filter == selected) NostrVaultIcons.Check else filter.icon,
                            contentDescription = if (filter == selected) "Selected" else null,
                            modifier = Modifier.size(18.dp),
                        )
                    },
                    onClick = {
                        expanded = false
                        onSelect(filter)
                    },
                )
            }
        }
    }
}

/** The Polls feed's Open / Closed / All menu. iOS PollStatusFilterMenu. */
@Composable
private fun PollStatusFilterButton(
    selected: com.nostrvault.data.model.PollStatusFilter,
    onChange: (com.nostrvault.data.model.PollStatusFilter) -> Unit,
) {
    val colors = LocalNostrVaultColors.current
    var expanded by remember { mutableStateOf(false) }
    val all = selected == com.nostrvault.data.model.PollStatusFilter.ALL
    Box {
        IconButton(
            onClick = { expanded = true },
            modifier = Modifier
                .size(32.dp)
                .semantics { stateDescription = selected.label },
        ) {
            Icon(
                imageVector = NostrVaultIcons.FilterMenu,
                contentDescription = "Poll status",
                tint = if (all) SecondaryText else colors.primary,
                modifier = Modifier.size(18.dp),
            )
        }
        ChromeDropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
            com.nostrvault.data.model.PollStatusFilter.entries.forEach { filter ->
                DropdownMenuItem(
                    text = { Text(filter.label) },
                    leadingIcon = {
                        if (filter == selected) {
                            Icon(NostrVaultIcons.Check, contentDescription = "Selected", modifier = Modifier.size(18.dp))
                        }
                    },
                    onClick = {
                        expanded = false
                        onChange(filter)
                    },
                )
            }
        }
    }
}

/**
 * Global's language picker. Pick any number of languages; none picked shows
 * every language. The menu closes after each pick, so a tap meant to close it
 * that lands on the first row doesn't leave it open; open it again to add
 * another language. The device's own languages come first.
 */
@Composable
private fun LanguageFilterButton(selected: List<String>, onChange: (List<String>) -> Unit) {
    val colors = LocalNostrVaultColors.current
    var expanded by remember { mutableStateOf(false) }
    val languages = remember {
        val locales = android.os.LocaleList.getDefault()
        FeedLanguage.pickerList((0 until locales.size()).map { locales[it].toLanguageTag() })
    }
    Box {
        IconButton(
            onClick = { expanded = true },
            modifier = Modifier
                .size(32.dp)
                .semantics { stateDescription = FeedLanguage.summary(selected) },
        ) {
            Icon(
                imageVector = if (selected.isEmpty()) NostrVaultIcons.LanguagesOutline else NostrVaultIcons.Languages,
                contentDescription = "Languages",
                tint = if (selected.isEmpty()) SecondaryText else colors.primary,
                modifier = Modifier.size(18.dp),
            )
        }
        ChromeDropdownMenu(
            expanded = expanded,
            onDismissRequest = { expanded = false },
            modifier = Modifier.heightIn(max = 420.dp),
        ) {
            DropdownMenuItem(
                text = { Text("All languages") },
                leadingIcon = {
                    Icon(
                        imageVector = if (selected.isEmpty()) NostrVaultIcons.Check else NostrVaultIcons.GlobeOutline,
                        contentDescription = null,
                        modifier = Modifier.size(18.dp),
                    )
                },
                onClick = {
                    expanded = false
                    onChange(emptyList())
                },
            )
            HorizontalDivider()
            languages.forEach { language ->
                val isOn = language.code in selected
                DropdownMenuItem(
                    text = { Text(language.displayName()) },
                    leadingIcon = {
                        if (isOn) {
                            Icon(NostrVaultIcons.Check, contentDescription = "Selected", modifier = Modifier.size(18.dp))
                        } else {
                            Spacer(Modifier.size(18.dp))
                        }
                    },
                    onClick = {
                        expanded = false
                        onChange(if (isOn) selected - language.code else selected + language.code)
                    },
                )
            }
        }
    }
}

/** Following and Global, the pair every feed with the choice shows. */
@Composable
private fun ScopeButtons(global: Boolean, onFollowing: () -> Unit, onGlobal: () -> Unit, unpicked: Boolean = false) {
    val colors = LocalNostrVaultColors.current
    val following = !global && !unpicked
    val everyone = global && !unpicked
    IconButton(onClick = onFollowing, modifier = Modifier.size(40.dp)) {
        Icon(
            imageVector = if (following) NostrVaultIcons.People else NostrVaultIcons.PeopleOutline,
            contentDescription = "Following",
            tint = if (following) colors.primary else SecondaryText,
            modifier = Modifier.size(18.dp),
        )
    }
    IconButton(onClick = onGlobal, modifier = Modifier.size(40.dp)) {
        Icon(
            imageVector = if (everyone) NostrVaultIcons.Globe else NostrVaultIcons.GlobeOutline,
            contentDescription = "Global",
            tint = if (everyone) colors.primary else SecondaryText,
            modifier = Modifier.size(18.dp),
        )
    }
}
