package com.nostrvault.ui.components

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.groups.GroupLink
import com.nostrvault.data.model.groups.GroupPostLinks
import com.nostrvault.ui.theme.NostrVaultIcons

/**
 * A group link in a condensed line, which can't draw it inline: "Group host'id",
 * whose tap opens the group's preview (one Join opens the chat) without opening
 * the line. Apple: CondensedNoteLine's group link; web: CondensedNote.jsx.
 */
@Composable
internal fun CondensedGroupChip(link: String, invite: GroupLink.Invite, tint: Color) {
    val uriHandler = LocalUriHandler.current
    val label = GroupPostLinks.label(invite)
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(3.dp),
        modifier = Modifier
            .clickable(onClickLabel = "Open group") { try { uriHandler.openUri(link) } catch (_: Exception) {} }
            .semantics(mergeDescendants = true) { contentDescription = label },
    ) {
        Icon(NostrVaultIcons.LinkIcon, contentDescription = null, tint = tint.copy(alpha = 0.8f), modifier = Modifier.size(10.dp))
        Text(label, color = tint.copy(alpha = 0.9f), fontSize = 11.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}
