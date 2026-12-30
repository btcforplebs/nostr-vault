package com.nostrvault.ui.components

import androidx.compose.foundation.layout.size
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.nostrvault.ui.navigation.WebSide
import com.nostrvault.ui.theme.SecondaryText

/** Flips the WoT tab to [to]: the last button at its top right, in the same spot on both sides. */
@Composable
internal fun WebSideFlip(to: WebSide, onFlip: () -> Unit) {
    IconButton(onClick = onFlip, modifier = Modifier.size(40.dp)) {
        Icon(to.icon, contentDescription = to.spoken, tint = SecondaryText, modifier = Modifier.size(22.dp))
    }
}
