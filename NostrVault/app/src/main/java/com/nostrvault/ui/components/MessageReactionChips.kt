package com.nostrvault.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.ReactionChip
import com.nostrvault.service.CustomEmoji
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.SecondaryGroupedBg
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.WindowBackground

/**
 * The reactions on a chat bubble (DM or group), as small chips that sit over the bubble's lower
 * corner: one per emoji with its count past one. Yours is outlined in the accent; tapping a chip
 * calls [onTap] with its content (step 4 uses it to take yours back or add the same).
 */
@Composable
fun MessageReactionChips(
    chips: List<ReactionChip>,
    modifier: Modifier = Modifier,
    onTap: ((ReactionChip) -> Unit)? = null,
) {
    if (chips.isEmpty()) return
    val colors = LocalNostrVaultColors.current
    Row(horizontalArrangement = Arrangement.spacedBy(4.dp), modifier = modifier) {
        for (chip in chips.take(MAX_CHIPS)) {
            val shape = RoundedCornerShape(12.dp)
            val custom = chip.emojiUrl?.let { url ->
                chip.content.trim().removeSurrounding(":").takeIf { CustomEmoji.isValidShortcode(it) }?.let { CustomEmoji(it, url) }
            }
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(3.dp),
                modifier = Modifier
                    .clip(shape)
                    .background(SecondaryGroupedBg, shape)
                    .border(1.dp, if (chip.mine) colors.primary else WindowBackground, shape)
                    .then(if (onTap != null) Modifier.clickable { onTap(chip) } else Modifier)
                    .semantics { contentDescription = "${chip.content} ${chip.count}" + if (chip.mine) ", yours" else "" }
                    .padding(horizontal = 6.dp, vertical = 2.dp),
            ) {
                ReactionGlyph(emoji = if (custom != null) chip.content else reactionDisplayEmoji(chip.content), custom = custom, fontSize = 13.sp)
                if (chip.count > 1) {
                    Text("${chip.count}", color = SecondaryText, fontSize = 11.sp, fontWeight = FontWeight.SemiBold)
                }
            }
        }
    }
}

private const val MAX_CHIPS = 6
