package com.nostrvault.ui.screens.feed

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.theme.NostrVaultIcons

/** Whether the Classic search field is open; the toolbar magnifier flips it. */
internal object ReelsClassicSearchUi {
    var open by mutableStateOf(false)
}

/**
 * The search over the Classic archive, laid over the top of the reels. Runs
 * a NIP-50 search on diVine's relay when the keyboard's Search is pressed;
 * the cross clears it and closes the field.
 */
@Composable
internal fun ReelsClassicSearchBar(
    activeQuery: String,
    onSearch: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    var text by remember(activeQuery) { mutableStateOf(activeQuery) }
    val focus = remember { FocusRequester() }
    val focusManager = LocalFocusManager.current
    LaunchedEffect(Unit) { if (activeQuery.isEmpty()) focus.requestFocus() }

    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        modifier = modifier
            .widthIn(max = 520.dp)
            .fillMaxWidth()
            .padding(horizontal = 14.dp)
            .height(44.dp)
            .background(Color.Black.copy(alpha = 0.55f), RoundedCornerShape(22.dp))
            .padding(start = 14.dp),
    ) {
        Icon(
            imageVector = NostrVaultIcons.Search,
            contentDescription = null,
            tint = Color.White.copy(alpha = 0.8f),
            modifier = Modifier.size(18.dp),
        )
        Box(Modifier.weight(1f), contentAlignment = Alignment.CenterStart) {
            if (text.isEmpty()) {
                Text("Search classic vines", color = Color.White.copy(alpha = 0.55f), fontSize = 15.sp)
            }
            BasicTextField(
                value = text,
                onValueChange = { text = it },
                singleLine = true,
                textStyle = TextStyle(color = Color.White, fontSize = 15.sp),
                cursorBrush = SolidColor(Color.White),
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                keyboardActions = KeyboardActions(onSearch = {
                    onSearch(text)
                    focusManager.clearFocus()
                }),
                modifier = Modifier.fillMaxWidth().focusRequester(focus),
            )
        }
        // As Apple's ReelsClassicSearchBar: an X that only clears (shown with text), then "Close".
        if (text.isNotEmpty()) IconButton(
            onClick = {
                text = ""
                onSearch("")
                focus.requestFocus()
            },
            modifier = Modifier.size(44.dp),
        ) {
            Icon(
                imageVector = NostrVaultIcons.Dismiss,
                contentDescription = "Clear search",
                tint = Color.White.copy(alpha = 0.7f),
                modifier = Modifier.size(18.dp),
            )
        }
        androidx.compose.material3.TextButton(
            onClick = {
                text = ""
                onSearch("")
                ReelsClassicSearchUi.open = false
                focusManager.clearFocus()
            },
            modifier = Modifier.heightIn(min = 44.dp),
        ) {
            Text("Close", color = Color.White, fontSize = 14.sp, fontWeight = androidx.compose.ui.text.font.FontWeight.SemiBold)
        }
    }
}
