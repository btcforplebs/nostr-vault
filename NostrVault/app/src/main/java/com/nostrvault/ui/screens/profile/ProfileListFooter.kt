package com.nostrvault.ui.screens.profile

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.SecondaryText

/**
 * The bottom of a profile's list: a small loading bar while older posts are
 * on their way, Try again when no relay answers, nothing at the end. Twin of
 * iOS `ProfileListFooter`.
 */
@Composable
internal fun ProfileListFooter(end: ProfileListEnd, turn: Int, onLoad: () -> Unit, onRetry: () -> Unit) {
    // Again after every page: one that leaves the end on screen asks for the next.
    LaunchedEffect(end, turn) { if (end == ProfileListEnd.MORE) onLoad() }
    if (end == ProfileListEnd.END) { Spacer(Modifier.height(24.dp)); return }
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(8.dp),
        modifier = Modifier.fillMaxWidth().padding(16.dp),
    ) {
        when (end) {
            ProfileListEnd.NO_ANSWER -> {
                Text("No relay answered, so more posts can't load.", color = SecondaryText, fontSize = 12.sp, textAlign = TextAlign.Center)
                FooterButton("Try again", onRetry)
            }
            ProfileListEnd.PAUSED -> FooterButton("Look further back", onRetry)
            else -> LinearProgressIndicator(
                color = LocalNostrVaultColors.current.primary,
                trackColor = SecondaryText.copy(alpha = 0.2f),
                modifier = Modifier.width(96.dp).height(4.dp).clip(RoundedCornerShape(2.dp)).semantics { contentDescription = "Loading older posts" },
            )
        }
    }
}

@Composable
private fun FooterButton(title: String, onClick: () -> Unit) {
    TextButton(onClick = onClick) {
        Text(title, color = LocalNostrVaultColors.current.primaryText, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
    }
}
