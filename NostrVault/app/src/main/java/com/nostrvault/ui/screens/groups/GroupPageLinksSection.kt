package com.nostrvault.ui.screens.groups

import android.util.LruCache
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.groups.GroupPage
import com.nostrvault.ui.components.fetchOgMetadata
import com.nostrvault.ui.components.linkDomain
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.util.CleanMode
import com.nostrvault.util.LinkPreviewPrefs
import com.nostrvault.util.RelativeTime

/** Page titles already read ("" for a page without one), so opening a group again asks nothing. */
private val titles = LruCache<String, String>(100)

/**
 * "Links" on a group's page: the newest web links from the chat, with their
 * page's title when link previews are on. Nothing when there are none.
 * Apple twin: Views/Groups/GroupPageLinksSection.swift.
 */
@Composable
internal fun GroupPageLinksSection(links: List<GroupPage.Link>, nameOf: (String) -> String, onNeedProfiles: (List<String>) -> Unit) {
    if (links.isEmpty()) return
    LaunchedEffect(links) { onNeedProfiles(links.map { it.sender }.distinct()) }
    GroupPageSection("Links") {
        GroupPageCard {
            links.forEachIndexed { i, link ->
                if (i > 0) GroupPageDivider()
                LinkRow(link, nameOf)
            }
        }
    }
}

@Composable
private fun LinkRow(link: GroupPage.Link, nameOf: (String) -> String) {
    val uriHandler = LocalUriHandler.current
    // Settings → Privacy → Load link previews. Off, nothing is asked of the site; a .fips site never is (fetchOgMetadata).
    val loads = LinkPreviewPrefs.loads(LocalContext.current)
    var title by remember(link.url) { mutableStateOf(titles.get(link.url)) }
    LaunchedEffect(link.url, loads) {
        if (loads && title == null) title = fetchOgMetadata(link.url).title.orEmpty().trim().also { titles.put(link.url, it) }
    }
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.fillMaxWidth()
            .clickable(onClickLabel = "Open link") { runCatching { uriHandler.openUri(link.url) } }
            .padding(horizontal = 14.dp, vertical = 12.dp),
    ) {
        GroupPageMark(NostrVaultIcons.LinkIcon)
        Column(Modifier.weight(1f).padding(start = 12.dp)) {
            Text(
                CleanMode.shown(title?.takeIf { loads && it.isNotEmpty() } ?: linkDomain(link.url)),
                color = PrimaryText, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis,
            )
            Text(GroupPage.shortLink(link.url), color = SecondaryText, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(
                "${nameOf(link.sender)} · ${RelativeTime.numeric(link.createdAt, System.currentTimeMillis() / 1000)}",
                color = SecondaryText, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis,
            )
        }
    }
}
