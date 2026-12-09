package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.OnAccent
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText

/**
 * "Replying to Name" and the first line, over the chat's message box while a
 * reply is being written (GroupReply). ✕ drops the reply; the words stay.
 * Used by group chats and DMs. Apple twin: GroupReplyBar in Views/Groups/GroupReplyViews.swift.
 */
@Composable
fun GroupReplyBar(name: String, line: String, onCancel: () -> Unit, modifier: Modifier = Modifier) {
    val accent = LocalNostrVaultColors.current.primary
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        modifier = modifier.fillMaxWidth().height(IntrinsicSize.Min).padding(horizontal = 4.dp, vertical = 4.dp),
    ) {
        Box(Modifier.width(3.dp).fillMaxHeight().clip(RoundedCornerShape(2.dp)).background(accent))
        Column(Modifier.weight(1f)) {
            Text("Replying to $name", color = accent, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(line, color = SecondaryText, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        IconButton(onClick = onCancel, modifier = Modifier.size(32.dp)) {
            Icon(NostrVaultIcons.Dismiss, contentDescription = "Cancel reply", tint = SecondaryText, modifier = Modifier.size(18.dp))
        }
    }
}

/**
 * The quoted parent at the top of a reply bubble: its author and first line.
 * A tap scrolls the chat to the parent, when it is loaded ([onTap] null when not).
 * Apple twin: GroupReplyQuote in Views/Groups/GroupReplyViews.swift.
 */
@Composable
fun GroupReplyQuote(name: String, line: String, fromMe: Boolean, onTap: (() -> Unit)?, modifier: Modifier = Modifier) {
    val accent = LocalNostrVaultColors.current.primary
    val ink = if (fromMe) OnAccent else SecondaryText
    Row(
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        modifier = modifier
            .height(IntrinsicSize.Min)
            .clip(RoundedCornerShape(10.dp))
            .background(if (fromMe) Color.Black.copy(alpha = 0.15f) else PrimaryText.copy(alpha = 0.06f))
            .then(if (onTap != null) Modifier.clickable(onClick = onTap) else Modifier)
            .clearAndSetSemantics {
                contentDescription = "Reply to $name: $line"
                if (onTap != null) role = Role.Button
            }
            .padding(horizontal = 10.dp, vertical = 6.dp),
    ) {
        Box(Modifier.width(2.dp).fillMaxHeight().background(if (fromMe) OnAccent.copy(alpha = 0.8f) else accent))
        Column {
            Text(name, color = ink, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(line, color = ink.copy(alpha = 0.85f), fontSize = 12.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
        }
    }
}
