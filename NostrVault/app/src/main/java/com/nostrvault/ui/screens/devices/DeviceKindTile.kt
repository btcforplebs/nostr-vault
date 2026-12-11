package com.nostrvault.ui.screens.devices

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Computer
import androidx.compose.material.icons.filled.Dns
import androidx.compose.material.icons.filled.Language
import androidx.compose.material.icons.filled.PhoneAndroid
import androidx.compose.material.icons.filled.SettingsCell
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.unit.dp

internal val DevicesRules.Kind.icon: ImageVector get() = when (this) {
    DevicesRules.Kind.COMPUTER -> Icons.Filled.Computer
    DevicesRules.Kind.HOME_BOX -> Icons.Filled.Dns
    DevicesRules.Kind.PHONE -> Icons.Filled.PhoneAndroid
    DevicesRules.Kind.SPARE_PHONE -> Icons.Filled.SettingsCell
    DevicesRules.Kind.BROWSER -> Icons.Filled.Language
}

/** A device kind's tile: a white glyph on the teal square the lists use (as [RoleTile]). */
@Composable
internal fun KindTile(kind: DevicesRules.Kind) {
    Box(Modifier.size(32.dp).background(Color(0xFF00C7D9), RoundedCornerShape(8.dp)), contentAlignment = Alignment.Center) {
        Icon(kind.icon, contentDescription = null, tint = Color.White, modifier = Modifier.size(20.dp))
    }
}
