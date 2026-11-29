package com.nostrvault.ui.screens.settings

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.components.PostStyle
import com.nostrvault.ui.theme.BorderHairline
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.Surface1
import com.nostrvault.ui.theme.Surface3
import com.nostrvault.ui.theme.TertiaryText

/**
 * Settings > Appearance > Posts: Carded / Uncarded, one segmented row, laid
 * out like [AppearanceModeRow]. Twin of the Posts picker on iOS and web.
 */
@Composable
fun PostStyleRow(style: PostStyle, onPick: (PostStyle) -> Unit) {
    SettingHeading("Posts")
    Row(
        modifier = Modifier
            .padding(top = 8.dp)
            .fillMaxWidth()
            .clip(RoundedCornerShape(10.dp))
            .background(Surface1)
            .border(1.dp, BorderHairline, RoundedCornerShape(10.dp))
            .padding(3.dp),
        horizontalArrangement = Arrangement.spacedBy(3.dp),
    ) {
        listOf(PostStyle.CARDED to "Carded", PostStyle.UNCARDED to "Uncarded").forEach { (option, title) ->
            val on = style == option
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .weight(1f)
                    .clip(RoundedCornerShape(8.dp))
                    .background(if (on) Surface3 else Surface1)
                    .clickable(role = Role.RadioButton) { onPick(option) }
                    .padding(vertical = 8.dp)
                    .testTag("appearance.postStyle.${option.key}"),
            ) {
                Text(
                    title,
                    color = if (on) PrimaryText else SecondaryText,
                    fontSize = 14.sp,
                    fontWeight = if (on) FontWeight.SemiBold else FontWeight.Normal,
                )
            }
        }
    }
    Text(
        if (style == PostStyle.UNCARDED) "Posts sit flat, edge to edge, with a line between them."
        else "Each post sits on its own card.",
        color = TertiaryText,
        fontSize = 12.sp,
        modifier = Modifier.padding(top = 6.dp),
    )
}
