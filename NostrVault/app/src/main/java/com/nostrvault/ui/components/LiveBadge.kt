package com.nostrvault.ui.components

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.Motion

/**
 * A group voice room is live (relay-signed 39004 lists someone, GroupLive):
 * a small red "Live" capsule on the Messages tab, in the unread dot's place.
 * Apple twin: LiveBadge (Tory); web: Tara.
 */
@Composable
fun LiveTabBadge(isShown: Boolean, modifier: Modifier = Modifier) {
    AnimatedVisibility(
        visible = isShown,
        enter = scaleIn(Motion.pop(), initialScale = 0.4f) + fadeIn(Motion.fade()),
        exit = scaleOut(Motion.fade(), targetScale = 0.4f) + fadeOut(Motion.fade()),
        modifier = modifier,
    ) {
        Text(
            "Live",
            color = Color.White,
            fontSize = 9.sp,
            lineHeight = 10.sp,
            fontWeight = FontWeight.Bold,
            modifier = Modifier
                .border(1.5.dp, Color.Black.copy(alpha = 0.55f), RoundedCornerShape(50))
                .padding(1.5.dp)
                .background(ErrorRed, RoundedCornerShape(50))
                .padding(horizontal = 5.dp, vertical = 1.dp),
        )
    }
}

/** A group row's "Live · N": how many people the relay lists in its voice room. Nothing when 0. */
@Composable
fun LiveCountPill(count: Int, modifier: Modifier = Modifier) {
    if (count <= 0) return
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
        modifier = modifier
            .background(ErrorRed.copy(alpha = 0.14f), RoundedCornerShape(50))
            .padding(horizontal = 7.dp, vertical = 2.dp)
            .semantics { contentDescription = "Voice room live, $count in it" },
    ) {
        Box(Modifier.size(6.dp).background(ErrorRed, CircleShape))
        Text(liveCountText(count), color = ErrorRed, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
    }
}

/** "Live · 3". */
fun liveCountText(count: Int): String = "Live · $count"
