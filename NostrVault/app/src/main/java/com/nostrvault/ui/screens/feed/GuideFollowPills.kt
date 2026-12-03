package com.nostrvault.ui.screens.feed

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.OnAccent
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.vaultguide.FillYourFeedGuide
import com.nostrvault.vaultguide.FillYourVaultCoordinator

/**
 * Follow right on the row while the Fill your feed meter is up (first-run
 * report 2026-12-03, break 4): the only way used to be the profile card,
 * which grows while its posts load and moved Follow out from under a fast
 * tap. One tap here; the card stays for "look first" (a tap on the name).
 * Once followed the pill reads "Following" and does nothing, so a second tap
 * can never unfollow.
 */
object GuideFollowPills {
    /** Pills under one thread card at most, so a busy thread stays a row. */
    const val MAX_PER_ROW = 3

    /** Who gets a pill: each author once, in order, never you. */
    fun authors(pubkeys: List<String>, self: String): List<String> =
        pubkeys.distinct().filter { it != self && it.isNotEmpty() }.take(MAX_PER_ROW)

    fun label(name: String, following: Boolean): String = if (following) "✓ Following $name" else "+ Follow $name"
}

/** True while the Fill your feed meter is drawn. */
@Composable
fun rememberGuideMeterShowing(): Boolean {
    val phase by FillYourVaultCoordinator.phase.collectAsState()
    val meterOn by FillYourVaultCoordinator.meterOn.collectAsState()
    return FillYourFeedGuide.showsMeter(phase, meterOn)
}

@Composable
internal fun GuideFollowPillRow(
    authors: List<String>,
    profiles: Map<String, FeedProfile>,
    followed: Set<String>,
    onFollow: (String) -> Unit,
) {
    if (authors.isEmpty()) return
    Row(
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        modifier = Modifier
            .fillMaxWidth()
            .horizontalScroll(rememberScrollState())
            .padding(start = 16.dp, end = 16.dp, bottom = 4.dp),
    ) {
        for (pk in authors) {
            val name = profiles[pk]?.bestName ?: (pk.take(8) + "…")
            GuideFollowPill(name = name, following = pk in followed, onClick = { onFollow(pk) })
        }
    }
}

@Composable
private fun GuideFollowPill(name: String, following: Boolean, onClick: () -> Unit) {
    val primary = LocalNostrVaultColors.current.primary
    val shape = RoundedCornerShape(50)
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .heightIn(min = 48.dp)
            // The whole 48 dp box takes the tap, not just the drawn pill.
            .then(if (following) Modifier else Modifier.clickable(role = Role.Button, onClick = onClick))
            .semantics { contentDescription = if (following) "Following $name" else "Follow $name" },
    ) {
        Text(
            text = GuideFollowPills.label(name, following),
            color = if (following) SecondaryText else OnAccent,
            fontSize = 14.sp,
            fontWeight = FontWeight.SemiBold,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier
                .widthIn(max = 220.dp)
                .background(if (following) primary.copy(alpha = 0.12f) else primary, shape)
                .padding(horizontal = 14.dp, vertical = 7.dp),
        )
    }
}
