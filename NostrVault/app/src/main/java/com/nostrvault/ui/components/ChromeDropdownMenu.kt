package com.nostrvault.ui.components

import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.DropdownMenu
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.nostrvault.ui.theme.SolidChrome

/**
 * A Material [DropdownMenu] for the app's chrome (the author quick menu, the
 * feed header's filter menus). Off, it is the stock menu, unchanged. While
 * Settings › Appearance › Solid Buttons is on ([SolidChrome]) it takes the
 * solid look: opaque fill, crisp edge, soft shadow, like the glass pills.
 */
@Composable
fun ChromeDropdownMenu(
    expanded: Boolean,
    onDismissRequest: () -> Unit,
    modifier: Modifier = Modifier,
    content: @Composable ColumnScope.() -> Unit,
) {
    if (SolidChrome.on) {
        DropdownMenu(
            expanded = expanded,
            onDismissRequest = onDismissRequest,
            modifier = modifier,
            shape = RoundedCornerShape(14.dp),
            containerColor = SolidChrome.fill,
            tonalElevation = 0.dp,
            shadowElevation = 6.dp,
            border = SolidChrome.border,
            content = content,
        )
    } else {
        DropdownMenu(expanded = expanded, onDismissRequest = onDismissRequest, modifier = modifier, content = content)
    }
}
