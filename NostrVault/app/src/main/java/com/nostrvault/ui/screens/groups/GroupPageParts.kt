package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.groups.GroupMessage
import com.nostrvault.data.model.groups.GroupPage
import com.nostrvault.data.model.groups.GroupPresenceFaces
import com.nostrvault.data.model.groups.GroupWebFold
import com.nostrvault.ui.components.AvatarImage
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryGroupedBg
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.SeparatorColor
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.util.concurrent.ConcurrentHashMap

/*
 * What the sections of a group's page (GroupInfoScreen) share: the card, the
 * heading, a person's face, whose web judges it, and reading its messages once
 * per change. Apple twin: Views/Groups/GroupPageParts.swift.
 */

/** Your web, the people you blocked and your own accounts ([GroupWebFoldViewModel]). */
internal data class GroupPageWeb(val trusted: Set<String>, val blocked: Set<String>, val own: Set<String>) {
    /** Someone outside your web keeps their constellation: their picture's host would learn you looked. */
    fun showsFace(pubkey: String): Boolean = GroupPresenceFaces.showsFace(pubkey, trusted, blocked, own)
}

@Composable
internal fun rememberGroupPageWeb(webFold: GroupWebFoldViewModel): GroupPageWeb {
    val trusted by webFold.trusted.collectAsState()
    val blocked by webFold.blocked.collectAsState()
    val own by webFold.own.collectAsState()
    return remember(trusted, blocked, own) { GroupPageWeb(trusted, blocked, own) }
}

/** The messages of a page, judged and taken apart. */
internal data class GroupPageContent(
    val activity: GroupPage.Activity,
    val media: List<GroupPage.Media>,
    val links: List<GroupPage.Link>,
    /** The first photo of each message in [activity]'s rows that has one. */
    val photos: Map<String, GroupPage.Media>,
    val heldLabel: String,
)

/** Null until the first read is done. Each message is taken apart once, off the main thread. */
@Composable
internal fun rememberGroupPageContent(messages: List<GroupMessage>, web: GroupPageWeb, revealed: Set<String>): GroupPageContent? {
    val cache = remember { ConcurrentHashMap<String, GroupPage.Parts>() }
    val content by produceState<GroupPageContent?>(null, messages, web, revealed) {
        value = withContext(Dispatchers.Default) {
            val parts = { m: GroupMessage -> cache.getOrPut(m.id) { GroupPage.parts(m) } }
            val folds = messages.associate { it.id to GroupWebFold.fold(it, web.trusted, web.blocked, web.own, revealed) }
            val shown = messages.filter { folds[it.id] == GroupWebFold.Fold.SHOWN }
            val activity = GroupPage.activity(messages) { folds[it.id] ?: GroupWebFold.Fold.OUTSIDE }
            GroupPageContent(
                activity = activity,
                media = GroupPage.media(shown, parts),
                links = GroupPage.links(shown, parts = parts),
                photos = activity.rows.mapNotNull { m -> GroupPage.media(listOf(m), parts).firstOrNull { !it.isVideo }?.let { m.id to it } }.toMap(),
                heldLabel = GroupPage.heldLabel(activity.held, parts),
            )
        }
    }
    return content
}

/** The page's rounded card. */
@Composable
internal fun GroupPageCard(modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) {
    Column(modifier.fillMaxWidth().clip(RoundedCornerShape(20.dp)).background(SecondaryGroupedBg), content = content)
}

@Composable
internal fun GroupPageHeading(title: String, modifier: Modifier = Modifier) =
    Text(title, color = PrimaryText, fontSize = 17.sp, fontWeight = FontWeight.SemiBold, modifier = modifier.semantics { heading() })

/** A heading, an optional button at its right, and what is under it. */
@Composable
internal fun GroupPageSection(title: String, more: String? = null, onMore: () -> Unit = {}, content: @Composable () -> Unit) {
    Column(Modifier.fillMaxWidth()) {
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(horizontal = 4.dp)) {
            GroupPageHeading(title, Modifier.weight(1f))
            if (more != null) Text(
                more, color = LocalNostrVaultColors.current.primaryText, fontSize = 14.sp, fontWeight = FontWeight.SemiBold,
                modifier = Modifier.clip(RoundedCornerShape(8.dp)).clickable(role = Role.Button, onClick = onMore).padding(horizontal = 6.dp, vertical = 8.dp),
            )
        }
        Box(Modifier.padding(top = if (more != null) 3.dp else 9.dp)) { content() }
    }
}

/** The square mark at the front of a link's or the relay's row. */
@Composable
internal fun GroupPageMark(icon: ImageVector) {
    val accent = LocalNostrVaultColors.current.primary
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier.size(36.dp).background(accent.copy(alpha = 0.14f), RoundedCornerShape(10.dp)),
    ) { Icon(icon, null, tint = LocalNostrVaultColors.current.primaryText, modifier = Modifier.size(18.dp)) }
}

/** A person's picture, never fetched for someone outside your web. */
@Composable
internal fun GroupPageFace(pubkey: String, size: Dp, profiles: Map<String, FeedProfile>, web: GroupPageWeb) {
    val profile = profiles[pubkey]
    AvatarImage(url = profile?.pictureURL, pubkey = pubkey, size = size, displayName = profile?.bestName, load = web.showsFace(pubkey))
}

/** The line between two rows of a card, clear of the picture before it. */
@Composable
internal fun GroupPageDivider() = HorizontalDivider(Modifier.padding(start = 60.dp, end = 14.dp), color = SeparatorColor)

/** A card's one line when it has no rows: [text], or a spinner while there is nothing to say yet. */
@Composable
internal fun GroupPageEmpty(text: String?) {
    Box(contentAlignment = Alignment.Center, modifier = Modifier.fillMaxWidth().padding(18.dp)) {
        if (text == null) CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
        else Text(text, color = SecondaryText, fontSize = 14.sp, textAlign = TextAlign.Center)
    }
}
