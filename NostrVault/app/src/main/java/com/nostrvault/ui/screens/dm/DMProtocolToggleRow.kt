package com.nostrvault.ui.screens.dm

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.theme.*

@Composable
internal fun ProtocolToggleRow(
    useNIP04: Boolean,
    onToggle: () -> Unit,
) {
    val colors = LocalNostrVaultColors.current
    Surface(color = WindowBackground) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 6.dp),
        ) {
            Icon(
                imageVector = if (useNIP04) NostrVaultIcons.LockOpen else NostrVaultIcons.Lock,
                contentDescription = null,
                tint = if (useNIP04) ZapOrange.copy(alpha = 0.8f) else colors.primary.copy(alpha = 0.7f),
                modifier = Modifier.size(12.dp),
            )
            Text(
                text = if (useNIP04) "NIP-04 (legacy)" else "NIP-17 (encrypted)",
                color = SecondaryText.copy(alpha = 0.8f),
                fontSize = 11.sp,
                fontWeight = FontWeight.Medium,
            )
            Spacer(Modifier.weight(1f))
            Text(
                text = "Switch",
                color = colors.primaryText,
                fontSize = 11.sp,
                fontWeight = FontWeight.Medium,
                modifier = Modifier.clickable(onClick = onToggle),
            )
        }
    }
}
