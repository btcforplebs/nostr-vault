package com.nostrvault.ui.screens.feed

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.service.FeedService
import com.nostrvault.service.answerPublicFallbackCard
import com.nostrvault.service.publicFallbackCardCount
import com.nostrvault.ui.navigation.FloatingButtonRow
import com.nostrvault.ui.theme.*

/**
 * The one-time Following card: some follows have no relay list, so ask
 * whether to look for their notes on the public relays. The answer is saved
 * and Settings › Feed can change it. Same text as iOS and web. It floats over
 * the feed, above the Post button, so the list's rows don't move under it.
 */
@Composable
internal fun PublicFallbackCard(feedService: FeedService, modifier: Modifier = Modifier) {
    val countFlow = remember(feedService) { feedService.publicFallbackCardCount() }
    val count by countFlow.collectAsState(initial = null)
    val n = count ?: return
    val colors = LocalNostrVaultColors.current
    Surface(
        shape = RoundedCornerShape(16.dp),
        color = SecondaryGroupedBg,
        modifier = modifier
            .padding(horizontal = 16.dp)
            .padding(bottom = FloatingButtonRow.rowBottom + 72.dp)
            .widthIn(max = 480.dp)
            .fillMaxWidth()
            .shadow(6.dp, RoundedCornerShape(16.dp)),
    ) {
        Column(Modifier.padding(start = 16.dp, end = 8.dp, top = 14.dp, bottom = 4.dp)) {
            Text(
                text = publicFallbackCardText(n),
                color = PrimaryText,
                fontSize = 15.sp,
                fontWeight = FontWeight.Medium,
                modifier = Modifier.padding(end = 8.dp),
            )
            Row(
                horizontalArrangement = Arrangement.End,
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.fillMaxWidth(),
            ) {
                TextButton(onClick = { feedService.answerPublicFallbackCard(yes = false) }) {
                    Text("Not now", color = SecondaryText)
                }
                TextButton(onClick = { feedService.answerPublicFallbackCard(yes = true) }) {
                    Text("Yes", color = colors.primary, fontWeight = FontWeight.SemiBold)
                }
            }
        }
    }
}

/** The card's words, shared with iOS and web. */
internal fun publicFallbackCardText(n: Int): String =
    "$n ${if (n == 1) "person" else "people"} you follow ${if (n == 1) "has" else "have"} no relay list. " +
        "Look for their notes on public relays?"
