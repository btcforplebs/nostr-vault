package com.nostrvault.ui.components

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Surface
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.theme.BorderStrong
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.TertiaryGroupedBg
import kotlinx.coroutines.delay

/**
 * A Cashu token in a message: a tap copies it for a wallet. The app doesn't
 * read or redeem it, and no mint is asked about it.
 */
@Composable
internal fun MessageCashuChip(token: String) {
    val clipboard = LocalClipboardManager.current
    var copied by remember(token) { mutableStateOf(false) }
    LaunchedEffect(copied) {
        if (copied) { delay(1_500); copied = false }
    }
    Surface(shape = CircleShape, color = TertiaryGroupedBg, border = BorderStroke(1.dp, BorderStrong)) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier
                .tapNotHold {
                    clipboard.setText(AnnotatedString(token))
                    copied = true
                }
                .padding(horizontal = 12.dp, vertical = 8.dp),
        ) {
            CardText("Cashu token", LINE, color = PrimaryText)
            Spacer(Modifier.width(8.dp))
            CardText(if (copied) "Copied" else "Copy", LINE, color = LocalNostrVaultColors.current.primary)
        }
    }
}

private val LINE = CardShape.Line(14.sp, 20.sp, FontWeight.SemiBold)
