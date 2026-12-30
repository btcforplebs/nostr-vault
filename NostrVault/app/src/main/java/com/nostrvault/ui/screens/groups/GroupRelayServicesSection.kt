package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Bookmark
import androidx.compose.material.icons.filled.Code
import androidx.compose.material.icons.filled.EmojiEvents
import androidx.compose.material.icons.filled.Inbox
import androidx.compose.material.icons.filled.Inventory2
import androidx.compose.material.icons.filled.Person
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.LiveStream
import com.nostrvault.data.model.groups.RelayFeed
import com.nostrvault.data.model.groups.RelayPageAnswer
import com.nostrvault.data.model.groups.RelayService
import com.nostrvault.data.model.groups.RelayServiceRules
import com.nostrvault.ui.components.LiveStreamRouter
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.util.CleanMode

/**
 * What a relay runs, on its page: services, special feeds, and what works
 * behind the scenes. Only what answered yes ([RelayServiceRules]); a relay with
 * nothing has no section, and nothing is ever called off.
 * Apple twin: Views/Groups/GroupRelayServicesSection.swift.
 */
@Composable
internal fun GroupRelayServicesSection(
    relayUrl: String,
    /** Null while it is being found out. */
    answer: RelayPageAnswer?,
    /** Someone on air now, for Watch. */
    live: LiveStream?,
    onGroups: () -> Unit,
    onFeed: (RelayFeed) -> Unit,
) {
    if (answer == null) return
    val uriHandler = LocalUriHandler.current
    val service: @Composable (RelayService) -> Unit = { s ->
        val page = s.browsePath?.let { path -> RelayServiceRules.httpBase(relayUrl)?.plus(path) }
        when {
            s == RelayService.STREAMING && live != null -> ServiceRow(icon(s), s.title, s.detail, s.who, "Watch") { LiveStreamRouter.open(live) }
            s == RelayService.VOICE -> ServiceRow(icon(s), s.title, s.detail, s.who, "See groups", onGroups)
            page != null -> ServiceRow(icon(s), s.title, s.detail, s.who, "Browse") { runCatching { uriHandler.openUri(page) } }
            else -> ServiceRow(icon(s), s.title, s.detail, s.who)
        }
    }
    Column {
        Rows("Services", answer.services.filterNot { it.isBehindTheScenes }, service)
        Rows("Special feeds", answer.feeds) { feed ->
            val who = when (feed.readers) {
                RelayFeed.Readers.ANYONE -> "Anyone can read"
                RelayFeed.Readers.MEMBERS -> "Members only"
                null -> null
            }
            ServiceRow(relayFeedIcon(feed.kind), CleanMode.shown(feed.title), feed.kind.detail, who, "Open".takeIf { feed.readers == RelayFeed.Readers.ANYONE }) { onFeed(feed) }
        }
        Rows("Behind the scenes", answer.services.filter { it.isBehindTheScenes }, service)
    }
}

@Composable
private fun <T> Rows(title: String, items: List<T>, row: @Composable (T) -> Unit) {
    if (items.isEmpty()) return
    Column(Modifier.padding(top = 26.dp)) {
        GroupPageSection(title) {
            GroupPageCard {
                items.forEachIndexed { i, item ->
                    if (i > 0) GroupPageDivider()
                    row(item)
                }
            }
        }
    }
}

private fun icon(service: RelayService): ImageVector = when (service) {
    RelayService.STREAMING -> NostrVaultIcons.Live
    RelayService.VOICE -> NostrVaultIcons.Headphones
    RelayService.FILES -> NostrVaultIcons.Storage
    RelayService.WEBSITES -> NostrVaultIcons.Globe
    RelayService.CODE -> Icons.Filled.Code
    RelayService.SEARCH -> NostrVaultIcons.Search
    RelayService.PAID_POSTS -> NostrVaultIcons.Zap
    RelayService.LINK_PREVIEWS -> NostrVaultIcons.LinkIcon
}

internal fun relayFeedIcon(feed: RelayFeed.Kind): ImageVector = when (feed) {
    RelayFeed.Kind.INBOX -> Icons.Filled.Inbox
    RelayFeed.Kind.POPULAR -> NostrVaultIcons.Popular
    RelayFeed.Kind.UPPERMOST -> Icons.Filled.EmojiEvents
    RelayFeed.Kind.FAVORITES -> NostrVaultIcons.StarFill
    RelayFeed.Kind.MODERATED -> NostrVaultIcons.Verified
    RelayFeed.Kind.BOOKMARKS -> Icons.Filled.Bookmark
    RelayFeed.Kind.INTERNAL -> NostrVaultIcons.Lock
    RelayFeed.Kind.PERSONAL -> Icons.Filled.Inventory2
}

@Composable
private fun ServiceRow(icon: ImageVector, title: String, detail: String, who: String?, button: String? = null, onClick: () -> Unit = {}) {
    val colors = LocalNostrVaultColors.current
    Row(
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
        modifier = Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 12.dp),
    ) {
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.weight(1f).semantics(mergeDescendants = true) {}) {
            GroupPageMark(icon)
            Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text(title, color = PrimaryText, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                Text(detail, color = SecondaryText, fontSize = 13.sp)
                if (who != null) Row(verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Filled.Person, null, tint = SecondaryText, modifier = Modifier.size(12.dp))
                    Text(who, color = SecondaryText, fontSize = 12.sp, modifier = Modifier.padding(start = 5.dp))
                }
            }
        }
        if (button != null) Text(
            button, color = colors.primaryText, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, maxLines = 1,
            modifier = Modifier.clip(CircleShape).background(colors.primary.copy(alpha = 0.14f))
                .clickable(role = Role.Button, onClick = onClick).semantics { contentDescription = "$button, $title" }
                .padding(horizontal = 12.dp, vertical = 8.dp),
        )
    }
}
