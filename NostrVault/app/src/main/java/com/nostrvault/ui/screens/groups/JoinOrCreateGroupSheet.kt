package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryGroupedBg
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.TertiaryText

/** Join, on the relay row of Messages: into a group by its link, or a new one of your own. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun JoinOrCreateGroupSheet(onJoin: () -> Unit, onCreate: () -> Unit, onDismiss: () -> Unit) {
    ModalBottomSheet(
        onDismissRequest = onDismiss, containerColor = SecondaryGroupedBg,
        // Whole at once on a small phone too.
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
    ) {
        Column(Modifier.fillMaxWidth().navigationBarsPadding().padding(bottom = 12.dp)) {
            Choice(NostrVaultIcons.Groups, "Join a group", "With an invite, a link or its relay's address") { onDismiss(); onJoin() }
            Choice(NostrVaultIcons.Create, "Create a group", "On a relay that lets you make one") { onDismiss(); onCreate() }
        }
    }
}

@Composable
private fun Choice(icon: ImageVector, title: String, line: String, onClick: () -> Unit) {
    val accent = LocalNostrVaultColors.current.primary
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.fillMaxWidth().clickable(role = Role.Button, onClick = onClick).padding(horizontal = 20.dp, vertical = 14.dp),
    ) {
        Box(Modifier.size(44.dp).background(accent.copy(alpha = 0.12f), CircleShape), contentAlignment = Alignment.Center) {
            Icon(icon, null, tint = accent, modifier = Modifier.size(22.dp))
        }
        Column(Modifier.weight(1f).padding(horizontal = 14.dp)) {
            Text(title, color = PrimaryText, fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
            Text(line, color = SecondaryText, fontSize = 13.sp, modifier = Modifier.padding(top = 2.dp))
        }
        Icon(NostrVaultIcons.Navigate, null, tint = TertiaryText, modifier = Modifier.size(18.dp))
    }
}
