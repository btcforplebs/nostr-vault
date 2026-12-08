package com.nostrvault.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.VisibilityOff
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.service.FeedMuteCheck
import com.nostrvault.service.feedMuteCheck
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.TertiaryGroupedBg

/**
 * The active account's mute-list check, current as words are muted and
 * unmuted (or a synced list lands). For the surfaces that draw a post the
 * feed filter never saw: parent previews, quotes, bare repost originals.
 */
@Composable
fun rememberFeedMuteCheck(): FeedMuteCheck {
    val context = LocalContext.current
    val feedService = remember(context) {
        dagger.hilt.android.EntryPointAccessors
            .fromApplication(context.applicationContext, LiveEmbedEntryPoint::class.java)
            .feedService()
    }
    val config by feedService.configStore.config.collectAsState()
    return remember(feedService, config) { feedService.feedMuteCheck() }
}

/**
 * What stands in for a post your mute list hides when someone you see answers
 * or quotes it: one line, and Show opens the post (iOS MutedParentLine).
 */
@Composable
fun MutedPostLine(onShow: (() -> Unit)?, modifier: Modifier = Modifier) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(8.dp))
            .background(TertiaryGroupedBg)
            .then(if (onShow != null) Modifier.clickable(onClick = onShow) else Modifier)
            .padding(horizontal = 10.dp, vertical = 8.dp),
    ) {
        Icon(
            Icons.Outlined.VisibilityOff,
            contentDescription = null,
            tint = SecondaryText,
            modifier = Modifier.size(14.dp),
        )
        Spacer(Modifier.width(8.dp))
        Text(
            text = MUTED_POST_TEXT,
            color = SecondaryText,
            fontSize = 13.sp,
            modifier = Modifier.weight(1f),
        )
        if (onShow != null) {
            Text(
                text = "Show",
                color = LocalNostrVaultColors.current.primary,
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold,
            )
        }
    }
}

/** Same words as iOS MutedParentLine. */
const val MUTED_POST_TEXT = "Post hidden by your mute list"
