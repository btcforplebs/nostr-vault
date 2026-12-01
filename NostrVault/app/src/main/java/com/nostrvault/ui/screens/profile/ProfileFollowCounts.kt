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
 * `1.0k Following  639 in your web · 1.5k total`. Following opens its list;
 * the followers label first says why it counts only your web, then offers
 * the list. The Notes and Media counts already sit on their tabs, so only
 * these two are here.
 */
@Composable
internal fun ProfileFollowCounts(
    following: Int?,
    followers: FollowerLabel,
    onOpenFollowList: (FollowListTab) -> Unit,
) {
    var showWhy by remember { mutableStateOf(false) }
    Row(
        horizontalArrangement = Arrangement.spacedBy(18.dp),
        modifier = Modifier
            .fillMaxWidth()
            .padding(start = 16.dp, end = 16.dp, top = 12.dp),
    ) {
        FollowCount(following?.let(ProfileCountText::short) ?: "—", "Following") {
            onOpenFollowList(FollowListTab.FOLLOWING)
        }
        // Only followers inside your web (ProfileWebFollowers): your own from
        // the relay's follower ledger, someone else's from what your web shows.
        Box {
            FollowCount(followerValue(followers), followerSuffix(followers)) { showWhy = true }
            DropdownMenu(expanded = showWhy, onDismissRequest = { showWhy = false }) {
                Text(
                    FollowerLabel.WHY,
                    color = SecondaryText,
                    fontSize = 13.sp,
                    modifier = Modifier.widthIn(max = 280.dp).padding(horizontal = 16.dp, vertical = 8.dp),
                )
                DropdownMenuItem(
                    text = { Text("See followers") },
                    onClick = { showWhy = false; onOpenFollowList(FollowListTab.FOLLOWERS) },
                )
            }
        }
    }
}

/** "639", "48+" while more may be in your web, "—" before it is known. */
internal fun followerValue(label: FollowerLabel): String =
    label.inWeb?.let { ProfileCountText.short(it) + if (label.partial) "+" else "" } ?: "—"

/** "in your web · 1.5k total", or "in your web" when the total is unknown. */
internal fun followerSuffix(label: FollowerLabel): String =
    "in your web" + (label.total?.let { " · ${ProfileCountText.short(it)} total" } ?: "")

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
