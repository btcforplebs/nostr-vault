package com.nostrvault.ui.components

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalViewConfiguration
import androidx.compose.ui.platform.ViewConfiguration
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.DpSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.RepostGreen

/** The line's height, set rather than measured: a name in another script or with emoji is taller than the short key. */
internal val REPOSTER_LINE_HEIGHT = 16.sp

/** The reposter's name, or their short key until the profile has loaded: the line is there from the first frame. */
internal fun reposterName(reposter: String, profile: FeedProfile?): String =
    profile?.bestName ?: shortKey(reposter)

/**
 * "X reposted" under a condensed line's name (#4007), the full card's
 * [RepostAttributionLine] in the line's own layout. A tap opens the reposter's
 * profile; the rest of the line still opens the note. A long name is cut and
 * "reposted" stays. iOS: `RepostedByLine` in `CondensedNoteLine`.
 */
@Composable
internal fun CondensedReposterLine(
    reposter: String,
    profile: FeedProfile?,
    onProfileClick: (String) -> Unit,
) {
    val tint = RepostGreen.copy(alpha = 0.7f)
    val height = with(LocalDensity.current) { REPOSTER_LINE_HEIGHT.toDp() }
    // Compose widens a small target to 48 dp, which here would take taps meant
    // for the first words below. Only the line itself opens the profile.
    val touch = LocalViewConfiguration.current
    val exactTouch = remember(touch) {
        object : ViewConfiguration by touch { override val minimumTouchTargetSize = DpSize.Zero }
    }
    CompositionLocalProvider(LocalViewConfiguration provides exactTouch) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier
                // Stays put and fades first while the line opens, as the reply
                // line does in the post: the name and words travel through here.
                .linePart(LinePart.REPLY_TO)
                .height(height)
                .clickable(role = Role.Button, onClickLabel = "Open profile") { onProfileClick(reposter) },
        ) {
            Icon(
                imageVector = NostrVaultIcons.Repost,
                contentDescription = null,
                tint = tint,
                modifier = Modifier.size(10.dp),
            )
            Spacer(Modifier.width(4.dp))
            Text(
                text = reposterName(reposter, profile),
                color = tint,
                fontSize = 11.sp,
                fontWeight = FontWeight.Medium,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f, fill = false).wrapContentHeight(unbounded = true),
            )
            Text(
                text = " reposted",
                color = tint,
                fontSize = 11.sp,
                fontWeight = FontWeight.Medium,
                maxLines = 1,
                softWrap = false,
                modifier = Modifier.wrapContentHeight(unbounded = true),
            )
        }
    }
}
