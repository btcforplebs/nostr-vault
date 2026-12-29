package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.groups.RelayVisitedFeed
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryGroupedBg
import com.nostrvault.util.CleanMode

/**
 * Over the Relays feed while it shows a relay's special feed (RelayFeedVisit):
 * which one, and the way back to your own relays.
 * Apple twin: Views/Groups/RelayFeedVisitBar.swift.
 */
@Composable
internal fun RelayFeedVisitBar(visit: RelayVisitedFeed, onEnd: () -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 6.dp).background(SecondaryGroupedBg, RoundedCornerShape(14.dp)).padding(start = 14.dp, end = 6.dp),
    ) {
        Text(
            CleanMode.shown(visit.title), color = PrimaryText, fontSize = 14.sp, fontWeight = FontWeight.SemiBold,
            maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f),
        )
        Text(
            if (visit.before.isEmpty()) "Close" else "Back to your relays", color = LocalNostrVaultColors.current.primaryText, fontSize = 14.sp, fontWeight = FontWeight.SemiBold,
            modifier = Modifier.clip(RoundedCornerShape(10.dp)).clickable(role = Role.Button, onClick = onEnd).padding(horizontal = 8.dp, vertical = 12.dp),
        )
    }
}
