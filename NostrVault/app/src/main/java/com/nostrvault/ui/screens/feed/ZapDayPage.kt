package com.nostrvault.ui.screens.feed

import android.text.format.DateUtils
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.ZapDay
import com.nostrvault.ui.components.AvatarImage
import com.nostrvault.ui.theme.*

/** The zaps behind the dashboard's pill, one side at a time: who, when, for what, how much. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun ZapDayPage(
    day: ZapDay,
    side: ZapSide,
    onSide: (ZapSide) -> Unit,
    profiles: Map<String, FeedProfile>,
    posts: Map<String, FeedNote>,
    isLoading: Boolean,
    onRefresh: () -> Unit,
    onBack: () -> Unit,
    onNoteClick: (String) -> Unit,
    onProfileClick: (String) -> Unit,
    onSeeAll: (ZapSide) -> Unit,
) {
    val rows = if (side == ZapSide.TO_YOU) day.toYou else day.sent
    val now = remember(day) { System.currentTimeMillis() }
    Scaffold(
        topBar = {
            TopAppBar(
                title = {
                    Column {
                        Text("Zaps")
                        Text(if (isLoading) "Updating…" else "Last 24 hours, in sats", style = MaterialTheme.typography.labelMedium, color = SecondaryText)
                    }
                },
                navigationIcon = { IconButton(onClick = onBack) { Icon(NostrVaultIcons.Back, contentDescription = "Back") } },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = WindowBackground, titleContentColor = PrimaryText, navigationIconContentColor = PrimaryText,
                ),
            )
        },
        containerColor = WindowBackground,
    ) { padding ->
        PullToRefreshBox(isRefreshing = isLoading, onRefresh = onRefresh, modifier = Modifier.fillMaxSize().padding(padding)) {
            LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp)) {
                item {
                    Row(
                        Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(SecondaryGroupedBg).padding(4.dp).height(IntrinsicSize.Min),
                    ) {
                        SideButton(ZapSide.TO_YOU, day.satsToYou, side, Modifier.weight(1f).fillMaxHeight(), onSide)
                        SideButton(ZapSide.SENT, day.satsSent, side, Modifier.weight(1f).fillMaxHeight(), onSide)
                    }
                    Spacer(Modifier.height(20.dp))
                }
                if (rows.isNullOrEmpty()) item {
                    Text(
                        ZapRowWords.nothing(side, checked = rows != null), style = MaterialTheme.typography.bodySmall, color = SecondaryText,
                        textAlign = TextAlign.Center,
                        modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(SecondaryGroupedBg).padding(horizontal = 14.dp, vertical = 32.dp),
                    )
                } else itemsIndexed(rows, key = { _, z -> "${side.name}:${z.key}" }) { i, zap ->
                    val top = if (i == 0) 12.dp else 0.dp
                    val end = if (i == rows.lastIndex) 12.dp else 0.dp
                    Column(Modifier.clip(RoundedCornerShape(top, top, end, end)).background(SecondaryGroupedBg)) {
                        ZapRow(zap, side, profiles, posts[zap.postId], now, onNoteClick, onProfileClick)
                        if (i != rows.lastIndex) HorizontalDivider(Modifier.padding(horizontal = 14.dp), color = SeparatorColor.copy(alpha = 0.4f))
                    }
                }
                item {
                    Spacer(Modifier.height(20.dp))
                    Box(
                        Modifier.fillMaxWidth().clip(CircleShape).background(TertiaryGroupedBg).clickable(role = Role.Button) { onSeeAll(side) }
                            .heightIn(min = 48.dp).padding(horizontal = 16.dp, vertical = 10.dp),
                        contentAlignment = Alignment.Center,
                    ) { Text("See all in your Vault", style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.SemiBold, color = PrimaryText) }
                    Spacer(Modifier.height(20.dp))
                    Text(
                        if (side == ZapSide.TO_YOU) "Zaps only. Other payments into your wallet aren’t counted."
                        else "Zaps only, without fees. Other payments from your wallet aren’t counted. Zaps you sent from another app show up when they left a public receipt.",
                        style = MaterialTheme.typography.bodySmall, color = SecondaryText, modifier = Modifier.padding(horizontal = 4.dp),
                    )
                }
            }
        }
    }
}

@Composable
private fun SideButton(side: ZapSide, sats: Long?, shown: ZapSide, modifier: Modifier, onSide: (ZapSide) -> Unit) {
    Column(
        modifier
            .clip(RoundedCornerShape(11.dp))
            .background(if (side == shown) TertiaryGroupedBg else SecondaryGroupedBg)
            .selectable(selected = side == shown, role = Role.Tab) { onSide(side) }
            .padding(horizontal = 12.dp, vertical = 10.dp)
            .semantics(mergeDescendants = true) { contentDescription = ZapWords.spoken(side, sats).substringBefore(". ") },
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            ZapArrow(side, 16)
            Spacer(Modifier.width(5.dp))
            Text(sats?.let(ZapWords::sats) ?: "–", fontSize = 22.sp, lineHeight = 26.sp, fontWeight = FontWeight.Bold, color = PrimaryText,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        Text(if (side == ZapSide.TO_YOU) "zapped to you" else "you zapped", style = MaterialTheme.typography.bodySmall, color = SecondaryText)
    }
}

@Composable
private fun ZapRow(
    zap: ZapDay.Zap,
    side: ZapSide,
    profiles: Map<String, FeedProfile>,
    post: FeedNote?,
    now: Long,
    onNoteClick: (String) -> Unit,
    onProfileClick: (String) -> Unit,
) {
    val open: (() -> Unit)? = zap.postId?.let { id -> { onNoteClick(id) } } ?: zap.person?.let { p -> { onProfileClick(p) } }
    Row(
        Modifier.fillMaxWidth().then(if (open != null) Modifier.clickable(onClick = open) else Modifier)
            .padding(horizontal = 14.dp, vertical = 11.dp).semantics(mergeDescendants = true) {},
        verticalAlignment = Alignment.CenterVertically,
    ) {
        val person = zap.person
        if (person != null) {
            AvatarImage(profiles[person]?.pictureURL, person, 36.dp, displayName = profiles[person]?.bestName)
        } else {
            Box(Modifier.size(36.dp).background(TertiaryGroupedBg, CircleShape), contentAlignment = Alignment.Center) {
                Icon(if (zap.origin == ZapDay.Origin.LOG) NostrVaultIcons.Zap else NostrVaultIcons.Profile, contentDescription = null,
                    tint = SecondaryText, modifier = Modifier.size(18.dp))
            }
        }
        Spacer(Modifier.width(10.dp))
        val large = isLargeText()
        Column(Modifier.weight(1f)) {
            Text(ZapRowWords.title(zap, person?.let { zapRecipientName(profiles, it) }), style = MaterialTheme.typography.bodyMedium,
                fontWeight = FontWeight.SemiBold, color = PrimaryText, maxLines = if (large) 2 else 1, overflow = TextOverflow.Ellipsis)
            val ago = DateUtils.getRelativeTimeSpanString(zap.at * 1000, now, DateUtils.MINUTE_IN_MILLIS)
            Text("$ago · ${ZapRowWords.about(zap, side, post?.content)}", style = MaterialTheme.typography.bodySmall, color = SecondaryText,
                maxLines = if (large) 3 else 1, overflow = TextOverflow.Ellipsis)
        }
        Spacer(Modifier.width(10.dp))
        Text(ZapWords.sats(zap.sats), style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.SemiBold, color = PrimaryText)
    }
}

internal object ZapRowWords {
    fun title(zap: ZapDay.Zap, name: String?): String = when (zap.origin) {
        ZapDay.Origin.ANONYMOUS -> "Anonymous zap"
        ZapDay.Origin.BLOCKED -> "Someone you blocked"
        ZapDay.Origin.LOG -> "Zap sent"
        ZapDay.Origin.RECEIPT -> name ?: "Zap"
    }

    /** What it was for: the sender's words, else the post, as the wallet's history says it. */
    fun about(zap: ZapDay.Zap, side: ZapSide, post: String?): String {
        if (zap.origin == ZapDay.Origin.LOG) return "from this phone"
        zap.comment?.let { return "“${it.replace('\n', ' ')}”" }
        val text = post?.replace('\n', ' ')?.trim().orEmpty()
        return when {
            text.isNotEmpty() -> "on: ${text.take(120)}"
            zap.postId != null -> "on a post"
            side == ZapSide.TO_YOU -> "on your profile"
            else -> "on their profile"
        }
    }

    fun nothing(side: ZapSide, checked: Boolean): String = when {
        !checked -> "Couldn’t check the last 24 hours. Pull down to try again."
        side == ZapSide.TO_YOU -> "Nobody has zapped you in the last 24 hours."
        else -> "You haven’t zapped anyone in the last 24 hours."
    }
}
