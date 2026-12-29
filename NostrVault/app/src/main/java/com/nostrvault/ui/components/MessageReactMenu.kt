package com.nostrvault.ui.components

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.local.ReactionPick
import com.nostrvault.service.DMFileText
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText

/**
 * What a long press on a chat bubble (DM or group) opens, anchored to the bubble: the feed's quick
 * reaction bar (the person's own, from LocalReactionActions), a "+" for the feed's full emoji picker
 * (custom emoji included), and Copy for the words. [onPick] gets the reaction's text and, for a
 * custom emoji, its NIP-30 tag; the caller sends it, or takes it back when it is the one already
 * sent. Picking never publishes anything by itself: the feed's like path is not used here, so a
 * private message's id never reaches a public relay.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MessageReactMenu(
    expanded: Boolean,
    onDismiss: () -> Unit,
    copyText: String?,
    canReact: Boolean,
    onPick: (content: String, emojiTag: List<String>?) -> Unit,
    /** Reply to this message (the same path as swiping it left, SwipeToReply); null hides Reply. */
    onReply: (() -> Unit)? = null,
    /** More rows under Copy (a group admin's "Delete for everyone"). */
    extra: @Composable androidx.compose.foundation.layout.ColumnScope.() -> Unit = {},
) {
    val actions = LocalReactionActions.current
    val palette by rememberPalette(actions)
    var showPicker by remember { mutableStateOf(false) }
    val clipboard = LocalClipboardManager.current

    fun pick(p: ReactionPick) {
        actions?.recordUse?.invoke(p)
        val custom = p.custom
        onPick(custom?.content ?: p.content, custom?.tag())
        onDismiss()
    }

    DropdownMenu(expanded = expanded, onDismissRequest = onDismiss) {
        if (canReact) {
            Row(
                horizontalArrangement = Arrangement.spacedBy(2.dp),
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp),
            ) {
                for (p in palette.slots.take(QUICK)) {
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier.size(40.dp).clip(CircleShape).clickable { pick(p) }
                            .semantics { contentDescription = "React ${p.shortcode ?: p.content}" },
                    ) {
                        ReactionGlyph(emoji = p.content, custom = p.custom, fontSize = 22.sp)
                    }
                }
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier.size(40.dp).clip(CircleShape).clickable { showPicker = true }
                        .semantics { contentDescription = "More emoji" },
                ) {
                    Icon(NostrVaultIcons.Create, contentDescription = null, tint = SecondaryText, modifier = Modifier.size(20.dp))
                }
            }
            if (copyText != null || onReply != null) HorizontalDivider()
        }
        if (onReply != null) {
            DropdownMenuItem(
                text = { Text("Reply", color = PrimaryText) },
                leadingIcon = { Icon(NostrVaultIcons.Reply, contentDescription = null, tint = PrimaryText, modifier = Modifier.size(18.dp)) },
                onClick = { onDismiss(); onReply() },
            )
        }
        messageCopyText(copyText)?.let { words ->
            DropdownMenuItem(
                text = { Text("Copy", color = PrimaryText) },
                onClick = { clipboard.setText(AnnotatedString(words)); onDismiss() },
            )
        }
        extra()
    }

    if (showPicker) {
        val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
        EmojiPickerSheet(
            sheetState = sheetState,
            onDismiss = { showPicker = false; onDismiss() },
            onSelectEmoji = { onPick(it, null); showPicker = false; onDismiss() },
            onSelectCustom = { onPick(it.content, it.tag()); showPicker = false; onDismiss() },
        )
    }
}

private const val QUICK = 6

/** What Copy takes from a message: its words, with a locked file as its name. */
internal fun messageCopyText(text: String?): String? = text?.let(DMFileText::named)
