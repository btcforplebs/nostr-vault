package com.nostrvault.ui.components

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.BottomSheetDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.MessageReactions
import com.nostrvault.data.model.ReactionChip
import com.nostrvault.service.CustomEmoji
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryGroupedBg
import com.nostrvault.ui.theme.SecondaryText

/**
 * The reaction chips on a chat bubble (DM or group) with the who-reacted sheet behind them
 * (Logen 2026-12-06, Apple #3167): a tap opens [MessageReactorsSheet], a long press sends the
 * same emoji or takes yours back ([onToggle]; null when this message can't be reacted to).
 */
@Composable
fun MessageReactionChipsWithReactors(
    chips: List<ReactionChip>,
    me: String,
    profiles: Map<String, FeedProfile>,
    onNeedProfiles: (List<String>) -> Unit,
    onProfileClick: (String) -> Unit,
    onToggle: ((ReactionChip) -> Unit)?,
    modifier: Modifier = Modifier,
) {
    if (chips.isEmpty()) return
    var open by remember { mutableStateOf(false) }
    MessageReactionChips(chips, modifier, onTap = { open = true }, onLongPress = onToggle)
    if (open) {
        MessageReactorsSheet(
            chips = chips,
            me = me,
            profiles = profiles,
            onNeedProfiles = onNeedProfiles,
            onProfileClick = { open = false; onProfileClick(it) },
            onDismiss = { open = false },
        )
    }
}

/**
 * Who reacted to a message (DM or group): one section per emoji with each person's picture and
 * name, you listed first as "You", as in iMessage's tapback details. Names load if missing.
 * Apple twin: MessageReactorsSheet.swift.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MessageReactorsSheet(
    chips: List<ReactionChip>,
    me: String,
    profiles: Map<String, FeedProfile>,
    onNeedProfiles: (List<String>) -> Unit,
    onProfileClick: (String) -> Unit,
    onDismiss: () -> Unit,
) {
    val rows = remember(chips, me) { MessageReactions.reactorRows(chips, me) }
    LaunchedEffect(rows) { onNeedProfiles(rows.flatMap { it.second }.distinct()) }
    val mine = me.lowercase()
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        containerColor = SecondaryGroupedBg,
        shape = RoundedCornerShape(topStart = 16.dp, topEnd = 16.dp),
        dragHandle = { BottomSheetDefaults.DragHandle(color = SecondaryText) },
    ) {
        Column(Modifier.fillMaxWidth().padding(bottom = 32.dp)) {
            // Title with Done, as Apple's sheet; "No reactions now." when the last one went (web).
            Box(Modifier.fillMaxWidth().padding(horizontal = 8.dp)) {
                Text(
                    text = "Reactions",
                    color = PrimaryText,
                    fontWeight = FontWeight.Bold,
                    fontSize = 20.sp,
                    modifier = Modifier.align(Alignment.Center).semantics { heading() },
                )
                androidx.compose.material3.TextButton(onClick = onDismiss, modifier = Modifier.align(Alignment.CenterEnd)) {
                    Text("Done", fontWeight = FontWeight.SemiBold)
                }
            }
            Spacer(Modifier.padding(top = 12.dp))
            if (rows.isEmpty()) Text(
                "No reactions now.", color = SecondaryText, fontSize = 14.sp,
                modifier = Modifier.align(Alignment.CenterHorizontally).padding(vertical = 24.dp),
            )
            LazyColumn(Modifier.heightIn(max = 480.dp)) {
                for ((chip, people) in rows) {
                    val custom = chip.customEmoji()
                    val glyph = if (custom != null) chip.content else reactionDisplayEmoji(chip.content)
                    item(key = "h:${chip.content}") {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                            modifier = Modifier.padding(start = 20.dp, end = 20.dp, top = 12.dp, bottom = 4.dp),
                        ) {
                            ReactionGlyph(emoji = glyph, custom = custom, fontSize = 15.sp)
                            Text("${chip.count}", color = SecondaryText, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                        }
                    }
                    items(people, key = { "${chip.content}:$it" }) { pubkey ->
                        val profile = profiles[pubkey]
                        val isMe = pubkey == mine
                        val name = if (isMe) "You" else profile?.bestName ?: "${pubkey.take(8)}…"
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            modifier = Modifier
                                .fillMaxWidth()
                                .clickable(onClickLabel = "Open profile") { onProfileClick(pubkey) }
                                .clearAndSetSemantics { contentDescription = "$name, $glyph" }
                                .padding(horizontal = 20.dp, vertical = 8.dp),
                        ) {
                            AvatarImage(url = profile?.pictureURL, pubkey = pubkey, size = 32.dp, displayName = profile?.bestName)
                            Spacer(Modifier.width(10.dp))
                            Text(
                                text = name,
                                color = PrimaryText,
                                fontSize = 15.sp,
                                fontWeight = if (isMe) FontWeight.SemiBold else FontWeight.Normal,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f),
                            )
                            ReactionGlyph(emoji = glyph, custom = custom, fontSize = 17.sp)
                        }
                    }
                }
            }
        }
    }
}

private fun ReactionChip.customEmoji(): CustomEmoji? = emojiUrl?.let { url ->
    content.trim().removeSurrounding(":").takeIf { CustomEmoji.isValidShortcode(it) }?.let { CustomEmoji(it, url) }
}
