package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.groups.GroupWebFold
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.util.RelativeTime

/**
 * A group message held back by [GroupWebFold]: where its bubble would be, a
 * muted pill saying what it is and who sent it, and Reveal. No words, no
 * photos or videos, no avatar picture until Reveal. Apple twin:
 * Views/Groups/GroupFoldedRow.swift.
 */
@Composable
fun GroupFoldedRow(
    fold: GroupWebFold.Fold,
    senderName: String,
    label: String,
    createdAt: Long,
    onReveal: () -> Unit,
) {
    val accent = LocalNostrVaultColors.current.primary
    Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.Start, modifier = Modifier.fillMaxWidth()) {
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier.size(28.dp).clip(CircleShape).background(SecondaryText.copy(alpha = 0.15f)),
        ) {
            Icon(
                if (fold == GroupWebFold.Fold.BLOCKED) NostrVaultIcons.Blocked else NostrVaultIcons.Profile,
                null, tint = SecondaryText, modifier = Modifier.size(15.dp),
            )
        }
        Spacer(Modifier.size(8.dp))
        Column(modifier = Modifier.widthIn(max = 300.dp)) {
            Text(senderName, color = SecondaryText, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, maxLines = 1,
                modifier = Modifier.padding(horizontal = 6.dp))
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier
                    .clip(RoundedCornerShape(14.dp))
                    .background(SecondaryText.copy(alpha = 0.12f))
                    .clickable(role = Role.Button, onClick = onReveal)
                    .semantics(mergeDescendants = true) { contentDescription = "$label. Reveal" }
                    .padding(horizontal = 14.dp, vertical = 11.dp),
            ) {
                Text(label, color = SecondaryText, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f, fill = false))
                Spacer(Modifier.size(12.dp))
                Text("Reveal", color = accent, fontSize = 13.sp, fontWeight = FontWeight.Bold)
            }
            Text(RelativeTime.abbreviated(createdAt, System.currentTimeMillis() / 1000), color = SecondaryText.copy(alpha = 0.7f),
                fontSize = 11.sp, modifier = Modifier.padding(horizontal = 6.dp))
        }
    }
}
