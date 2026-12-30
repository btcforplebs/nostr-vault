package com.nostrvault.ui.screens.groups

import android.net.Uri
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.content.MediaType
import androidx.compose.foundation.content.consume
import androidx.compose.foundation.content.contentReceiver
import androidx.compose.foundation.content.hasMediaType
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.input.TextFieldLineLimits
import androidx.compose.foundation.text.input.TextFieldState
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.service.groups.GroupSending
import com.nostrvault.ui.components.PlainRefBar
import com.nostrvault.ui.components.showPost
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.OnAccent
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryGroupedBg
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.WindowBackground

/**
 * The message box and Send, or why this account can only read. The box is the state-based text field, because only
 * that one takes a photo: paste from the text menu or the keyboard's clipboard, a keyboard image or a photo dropped
 * on it goes to [onPasteImage] (the DMMessageField path); text in the same paste still goes in as text.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
internal fun GroupComposer(
    draft: TextFieldState,
    onPasteImage: (Uri) -> Unit,
    canSign: Boolean,
    canSend: Boolean,
    sending: Boolean,
    error: String?,
    onSend: () -> Unit,
    /** "Uploading 2 of 5…" while a message's photos go up. */
    status: String? = null,
    /** The picked photos and videos, over the box (GroupComposerTray). */
    tray: @Composable () -> Unit = {},
    /** The + button (ChatAttachMenu). */
    attach: @Composable () -> Unit = {},
) {
    val accent = LocalNostrVaultColors.current.primary
    Column(Modifier.fillMaxWidth().background(WindowBackground).navigationBarsPadding().padding(horizontal = 14.dp, vertical = 8.dp)) {
        if (error != null) Text(error, color = ErrorRed, fontSize = 12.sp, modifier = Modifier.padding(bottom = 4.dp))
        if (!canSign) {
            Text(GroupSending.READ_ONLY, color = SecondaryText, fontSize = 13.sp, textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth())
            return@Column
        }
        tray()
        if (status != null) Text(status, color = SecondaryText, fontSize = 12.sp, modifier = Modifier.padding(top = 4.dp))
        PlainRefBar(draft.text.toString(), isShown = !sending, onShow = draft::showPost)
        Row(verticalAlignment = Alignment.Bottom) {
            attach()
            TextField(
                state = draft,
                placeholder = { Text("Message…", color = SecondaryText) },
                lineLimits = TextFieldLineLimits.MultiLine(maxHeightInLines = 5),
                shape = RoundedCornerShape(22.dp),
                colors = TextFieldDefaults.colors(
                    focusedContainerColor = SecondaryGroupedBg, unfocusedContainerColor = SecondaryGroupedBg,
                    focusedIndicatorColor = androidx.compose.ui.graphics.Color.Transparent,
                    unfocusedIndicatorColor = androidx.compose.ui.graphics.Color.Transparent,
                    focusedTextColor = PrimaryText, unfocusedTextColor = PrimaryText,
                ),
                modifier = Modifier.weight(1f).contentReceiver { content ->
                    if (!content.hasMediaType(MediaType.Image)) return@contentReceiver content
                    // One photo per paste, as in DMs: the first one wins, the tray's + adds more.
                    var photo: Uri? = null
                    val rest = content.consume { item ->
                        val uri = item.uri ?: return@consume false
                        if (photo == null) photo = uri
                        true
                    }
                    photo?.let(onPasteImage)
                    rest
                },
            )
            Spacer(Modifier.size(10.dp))
            IconButton(
                onClick = onSend,
                enabled = canSend,
                modifier = Modifier.size(44.dp).clip(CircleShape).background(if (canSend) accent else accent.copy(alpha = 0.3f)),
            ) {
                Icon(NostrVaultIcons.ArrowUp, "Send", tint = OnAccent)
            }
        }
    }
}
