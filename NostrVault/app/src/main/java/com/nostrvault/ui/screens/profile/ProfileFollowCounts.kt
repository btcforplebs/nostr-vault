package com.nostrvault.ui.screens.profile

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.ui.semantics.semantics
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.theme.*

/**
 * `1.0k Following  1.5k Followers`: each opens the lists on its tab. The
 * Notes and Media counts already sit on their tabs, so only these two are here.
 */
@Composable
internal fun ProfileFollowCounts(
    counts: FollowCounts,
    onOpenFollowList: (FollowListTab) -> Unit,
) {
    Row(
        horizontalArrangement = Arrangement.spacedBy(18.dp),
        modifier = Modifier
            .fillMaxWidth()
            .padding(start = 16.dp, end = 16.dp, top = 12.dp),
    ) {
        FollowCount(followingText(counts), "Following") { onOpenFollowList(FollowListTab.FOLLOWING) }
        FollowCount(followersText(counts), "Followers") { onOpenFollowList(FollowListTab.FOLLOWERS) }
    }
}

/** "1.0k", or "—" before it is known. */
internal fun followingText(counts: FollowCounts): String =
    counts.following?.let(ProfileCountText::short) ?: "—"

/** "1.5k" from Vertex, "1.5k+" from relay counts, "—" before it is known. */
internal fun followersText(counts: FollowCounts): String =
    counts.followers?.let { ProfileCountText.short(it) + if (counts.followersPlus) "+" else "" } ?: "—"

@Composable
private fun FollowCount(value: String, label: String, onClick: () -> Unit) {
    Row(
        verticalAlignment = Alignment.Bottom,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
        modifier = Modifier
            .clip(RoundedCornerShape(4.dp))
            .clickable(role = androidx.compose.ui.semantics.Role.Button, onClick = onClick)
            .semantics(mergeDescendants = true) {},
    ) {
        Text(value, color = PrimaryText, fontSize = 14.sp, fontWeight = FontWeight.Bold, maxLines = 1,
            modifier = Modifier.alignByBaseline())
        Text(label, color = SecondaryText, fontSize = 13.sp, maxLines = 1, modifier = Modifier.alignByBaseline())
    }
}
