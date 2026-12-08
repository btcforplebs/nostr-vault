package com.nostrvault.ui.screens

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.SecondaryText

/**
 * Where a Relays-feed post goes, read-only (plan §2e): "Posting only to
 * relay.a, relay.b". A tap lists the full addresses. The picker itself lives
 * on the feed.
 */
@Composable
internal fun ComposeRelaysLine(relays: List<String>, modifier: Modifier = Modifier) {
    val colors = LocalNostrVaultColors.current
    var open by rememberSaveable { mutableStateOf(false) }
    Column(
        modifier
            .fillMaxWidth()
            .heightIn(min = 48.dp)
            .clickable(role = Role.Button, onClickLabel = if (open) "Hide the relays" else "Show the relays") { open = !open },
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(vertical = 6.dp)) {
            Icon(NostrVaultIcons.Relay, contentDescription = null, tint = colors.primary, modifier = Modifier.size(16.dp))
            Spacer(Modifier.width(8.dp))
            Text(ComposeRelaysTarget.line(relays), color = SecondaryText, fontSize = 13.sp)
        }
        if (open) relays.forEach { url ->
            Text(url, color = SecondaryText, fontSize = 12.sp, modifier = Modifier.padding(start = 24.dp, bottom = 4.dp))
        }
    }
}
