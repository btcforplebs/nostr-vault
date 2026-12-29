package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.WindowBackground

internal val GROUP_PAGE_BAR_HEIGHT = 56.dp

/**
 * The bar over a group's or a relay's page: clear over the banner, and solid
 * with [title] once the name has scrolled under it ([solid]).
 */
@Composable
internal fun GroupPageTopBar(title: String, solid: Boolean, onBack: () -> Unit, actions: @Composable RowScope.() -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.fillMaxWidth()
            .then(if (solid) Modifier.background(WindowBackground) else Modifier)
            .statusBarsPadding().height(GROUP_PAGE_BAR_HEIGHT).padding(horizontal = 4.dp),
    ) {
        GroupPageBarButton(NostrVaultIcons.Back, "Back", solid, onBack)
        Text(
            if (solid) title else "", color = PrimaryText, fontSize = 17.sp, fontWeight = FontWeight.SemiBold,
            maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f).padding(horizontal = 4.dp),
        )
        actions()
    }
}

/** A round button on [GroupPageTopBar], on a dark disc while it sits on the banner. */
@Composable
internal fun GroupPageBarButton(icon: ImageVector, label: String, solid: Boolean, onClick: () -> Unit) {
    IconButton(onClick = onClick) {
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier.size(38.dp).then(if (solid) Modifier else Modifier.background(Color.Black.copy(alpha = 0.4f), CircleShape)),
        ) { Icon(icon, label, tint = if (solid) LocalNostrVaultColors.current.primary else Color.White, modifier = Modifier.size(22.dp)) }
    }
}

/** The plain bar of a page opened from a group's page: People, Photos and videos, Group settings. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun GroupSubPageBar(title: String, onBack: () -> Unit) = TopAppBar(
    title = { Text(title, fontSize = 17.sp, fontWeight = FontWeight.SemiBold) },
    navigationIcon = {
        IconButton(onClick = onBack) { Icon(NostrVaultIcons.Back, "Back", tint = LocalNostrVaultColors.current.primary) }
    },
    colors = TopAppBarDefaults.topAppBarColors(containerColor = WindowBackground, titleContentColor = PrimaryText),
)
