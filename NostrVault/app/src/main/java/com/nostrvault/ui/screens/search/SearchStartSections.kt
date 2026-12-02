package com.nostrvault.ui.screens

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.theme.NostrVaultColorScheme
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.TertiaryText

// The search start page's sections, shared by the Search tab and the WoT page's search.

/** Recent searches as chips, with Clear. Nothing when there are none. */
@OptIn(ExperimentalLayoutApi::class)
internal fun LazyListScope.recentSearchesSection(
    recentSearches: List<String>,
    onPick: (String) -> Unit,
    onClear: () -> Unit,
) {
        // Recent searches section
        if (recentSearches.isNotEmpty()) {
            item {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        "Recent",
                        color = SecondaryText,
                        fontSize = 13.sp,
                        fontWeight = FontWeight.SemiBold,
                    )
                    TextButton(onClick = { onClear() }) {
                        Text("Clear", color = TertiaryText, fontSize = 12.sp)
                    }
                }
            }
            item {
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    recentSearches.forEach { recent ->
                        RecentSearchChip(
                            query = recent,
                            onClick = { onPick(recent) },
                        )
                    }
                }
                Spacer(Modifier.height(24.dp))
            }
        }
}

/** Hashtags most used in the loaded feed, as chips. Nothing when there are none. */
@OptIn(ExperimentalLayoutApi::class)
internal fun LazyListScope.trendingHashtagsSection(
    trendingHashtags: List<String>,
    colors: NostrVaultColorScheme,
    onTag: (String) -> Unit,
) {
        // Trending hashtags section
        if (trendingHashtags.isNotEmpty()) {
            item {
                Text(
                    "Trending",
                    color = SecondaryText,
                    fontSize = 13.sp,
                    fontWeight = FontWeight.SemiBold,
                )
                Spacer(Modifier.height(10.dp))
            }
            item {
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    trendingHashtags.forEach { tag ->
                        TrendingHashtagChip(
                            tag = tag,
                            // Opens the hashtag's own feed: posts tagged with it, not a word search.
                            onClick = { onTag(tag) },
                            colors = colors,
                        )
                    }
                }
                Spacer(Modifier.height(24.dp))
            }
        }
}
