package com.nostrvault.ui.screens.feed

import androidx.compose.foundation.layout.size
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.unit.dp
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.SecondaryText

/**
 * diVines' third choice after Following and Global: Classic, the original
 * 2013-17 Vines diVine re-published on its relay. While it is on, a
 * magnifier opens the search over the archive (ReelsClassicSearchBar).
 * Twins: Apple `ReelsClassicButtons`, web reels Classic button.
 */
@Composable
internal fun ReelsClassicButtons(
    classic: Boolean,
    searching: Boolean,
    onClassic: () -> Unit,
    onSearch: () -> Unit,
) {
    val colors = LocalNostrVaultColors.current
    IconButton(
        onClick = onClassic,
        modifier = Modifier
            .size(40.dp)
            .semantics { stateDescription = if (classic) "On" else "Off" },
    ) {
        Icon(
            imageVector = NostrVaultIcons.History,
            contentDescription = "Classic vines", // web REEL_SCOPES label (#3395)
            tint = if (classic) colors.primary else SecondaryText,
            modifier = Modifier.size(19.dp),
        )
    }
    if (classic) IconButton(onClick = onSearch, modifier = Modifier.size(40.dp)) {
        Icon(
            imageVector = NostrVaultIcons.Search,
            contentDescription = "Search classic vines",
            tint = if (searching) colors.primary else SecondaryText,
            modifier = Modifier.size(19.dp),
        )
    }
}
