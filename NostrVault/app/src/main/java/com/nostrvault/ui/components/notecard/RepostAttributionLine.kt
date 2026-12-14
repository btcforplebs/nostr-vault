package com.nostrvault.ui.components

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.RepostGreen

/**
 * The green "X reposted" line over a reposted note, in the feed card and the
 * note detail hero. Tapping it opens the reposter's profile (web NoteCard
 * `repostLine`). iOS: 10pt icon + 11pt medium text, all green at 70%,
 * indented to the name column, 10pt above the header.
 */
@Composable
internal fun RepostAttributionLine(
    reposter: String,
    reposterProfile: FeedProfile?,
    onProfileClick: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val repostTint = RepostGreen.copy(alpha = 0.7f)
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = modifier
            .padding(bottom = 10.dp, start = 52.dp)
            .clickable(role = Role.Button) { onProfileClick(reposter) },
    ) {
        Icon(
            imageVector = NostrVaultIcons.Repost,
            contentDescription = null,
            tint = repostTint,
            modifier = Modifier.size(10.dp),
        )
        Spacer(Modifier.width(4.dp))
        Text(
            text = "${reposterProfile?.bestName ?: shortKey(reposter)} reposted",
            color = repostTint,
            fontSize = 11.sp,
            fontWeight = FontWeight.Medium,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}
