package com.nostrvault.ui.screens

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.SecondaryText

/** "12 from outside your web" (iOS `VaultActivity.outsideLabel`). */
internal fun outsideLabel(count: Int): String = "$count from outside your web"

/**
 * The line people and notes from outside your web fold under until asked for
 * (Logen 2026-11-13 option B; search plan D4). [count] follows the Users /
 * Notes tab picked; the rows it opens come from [SearchRowPlan]. iOS twin:
 * `SearchView+Outside.swift`; web: `components/OutsideFold.jsx`.
 */
@Composable
internal fun OutsideFoldLine(count: Int, open: Boolean, onToggle: () -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        modifier = Modifier
            .fillMaxWidth()
            .clickable(role = Role.Button, onClick = onToggle)
            .semantics { stateDescription = if (open) "Shown" else "Hidden" }
            .padding(horizontal = 16.dp, vertical = 14.dp),
    ) {
        Icon(NostrVaultIcons.OutsideNetwork, contentDescription = null, tint = SecondaryText, modifier = Modifier.size(16.dp))
        Text(
            "${if (open) "Hide" else "Show"} ${outsideLabel(count)}",
            color = SecondaryText,
            fontSize = 13.sp,
            fontWeight = FontWeight.SemiBold,
        )
        Spacer(Modifier.weight(1f))
        Icon(
            if (open) NostrVaultIcons.ChevronUp else NostrVaultIcons.ChevronDown,
            contentDescription = null,
            tint = SecondaryText,
            modifier = Modifier.size(16.dp),
        )
    }
}
