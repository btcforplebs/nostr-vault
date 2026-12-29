package com.nostrvault.ui.screens.dm

import com.nostrvault.util.RelativeTime
import androidx.compose.foundation.text.input.TextFieldState
import androidx.compose.foundation.text.input.clearText
import androidx.compose.foundation.text.input.setTextAndPlaceCursorAtEnd
import androidx.compose.foundation.text.selection.LocalTextSelectionColors
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.text.selection.TextSelectionColors
import android.content.Context
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.SavedStateHandle
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.service.BlossomService
import com.nostrvault.service.DMMessage
import com.nostrvault.service.DMService
import com.nostrvault.service.canRetry
import com.nostrvault.service.launchDetached
import com.nostrvault.service.removeUnsent
import com.nostrvault.service.retrySend
import com.nostrvault.service.MediaPrivacy
import com.nostrvault.service.NostrService
import com.nostrvault.ui.components.AvatarImage
import com.nostrvault.ui.components.FullScreenMediaRouter
import com.nostrvault.ui.components.MediaSourceKey
import com.nostrvault.ui.components.MediaZoomSources
import com.nostrvault.ui.components.MessageMentionText
import com.nostrvault.ui.components.ChatMentionStrip
import com.nostrvault.ui.components.MessageReactionChipsWithReactors
import com.nostrvault.ui.components.MessageReactMenu
import com.nostrvault.ui.components.SwipeToReply
import com.nostrvault.ui.screens.groups.GroupReplyQuote
import com.nostrvault.data.model.MessageReactions
import androidx.compose.foundation.combinedClickable
import com.nostrvault.ui.components.reactionDisplayEmoji
import com.nostrvault.ui.components.RetryableAsyncImage
import com.nostrvault.ui.components.mediaZoomSource
import com.nostrvault.ui.theme.*
import dagger.hilt.android.lifecycle.HiltViewModel
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.util.*
import javax.inject.Inject

/** One message in a DM thread. A long press opens reactions and Copy (MessageReactMenu). */
@OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class)
@Composable
internal fun MessageBubble(
    message: DMMessage,
    isFromMe: Boolean,
    /** Pictures and videos wait for a tap: the conversation is still a request ([rememberHoldsMedia]). */
    holdMedia: Boolean = true,
    profiles: Map<String, FeedProfile> = emptyMap(),
    /** In a room, each message from someone else carries their name above it. */
    showSender: Boolean = false,
    onRetry: (() -> Unit)? = null,
    onRemove: () -> Unit = {},
    onProfileClick: (String) -> Unit = {},
    chips: List<com.nostrvault.data.model.ReactionChip> = emptyList(),
    /** Reacts with (content, NIP-30 tag), or takes yours back; null when this message can't be reacted to. */
    onReact: ((String, List<String>?) -> Unit)? = null,
    /** The parent's author and first line when this is a reply (DMReply), and a tap on it. */
    quote: Pair<String, String>? = null,
    onQuote: () -> Unit = {},
    /** Reply to it: the long-press Reply and a swipe left (SwipeToReply); null when it can't be replied to. */
    onReply: (() -> Unit)? = null,
    /** You, so the who-reacted sheet lists you as "You"; and its name loader. */
    me: String = "",
    onNeedProfiles: (List<String>) -> Unit = {},
) {
    val colors = LocalNostrVaultColors.current
    val oled = LocalOledMode.current
    var menuOpen by remember { mutableStateOf(false) }

    // iOS DMThreadView bubbles: own = solid primary→primaryDark gradient with
    // white text, others = dark gray; 75% max width, radius 18 with a 6dp tail.
    val bubbleShape = RoundedCornerShape(
        topStart = 18.dp,
        topEnd = 18.dp,
        bottomStart = if (isFromMe) 18.dp else 6.dp,
        bottomEnd = if (isFromMe) 6.dp else 18.dp,
    )
    val otherBubbleColor = lightOr(Surface1, if (oled) Color(0xFF14141A) else Color(0xFF292933))

    // A photo sent as its Blossom link shows as the photo; tap opens the viewer (iOS #288).
    val parts = remember(message.content, message.replyTo) {
        // A reply from another app may start with its parent's code, which the quote above already shows.
        DMAttachment.split(com.nostrvault.data.model.MessageLinks.withoutReplyCode(message.content, message.replyTo), withVideos = true)
    }
    val zoomOrigin = remember { MediaZoomSources.newOrigin() }
    val showText = parts.text.isNotEmpty() || (parts.images.isEmpty() && parts.videos.isEmpty() && parts.files.isEmpty())
    val held = rememberHeldMedia(parts.images + parts.videos, holding = holdMedia && !isFromMe)
    // What the full-screen viewer swipes through: never one still waiting for its tap.
    val media = held.shown

    SwipeToReply(onReply = onReply) {
    BoxWithConstraints(modifier = Modifier.fillMaxWidth()) {
        val maxBubbleWidth = maxWidth * 0.75f
        val photoSize = minOf(240.dp, maxWidth * 0.6f)
        // iOS: who sent it, a 28pt avatar beside their bubbles, level with the time.
        Row(verticalAlignment = Alignment.Bottom, modifier = Modifier.fillMaxWidth()) {
            if (!isFromMe) {
                val sender = profiles[message.senderPubkey]
                // Tapping the face opens the sender's profile, like the feed.
                val openSender = Modifier.clickable(
                    onClickLabel = "Open profile",
                ) { onProfileClick(message.senderPubkey) }
                if (sender != null) {
                    AvatarImage(
                        url = sender.pictureURL,
                        pubkey = message.senderPubkey,
                        size = 28.dp,
                        modifier = openSender,
                        displayName = sender.bestName,
                    )
                } else {
                    Box(openSender.size(28.dp).clip(CircleShape).background(SecondaryText.copy(alpha = 0.2f), CircleShape))
                }
                Spacer(Modifier.width(8.dp))
            }
            Column(
                horizontalAlignment = if (isFromMe) Alignment.End else Alignment.Start,
                modifier = Modifier.weight(1f),
            ) {
                if (showSender && !isFromMe) {
                    Text(
                        text = DMRoomNames.name(message.senderPubkey, profiles),
                        color = SecondaryText,
                        fontSize = 12.sp,
                        fontWeight = FontWeight.Medium,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.padding(start = 6.dp, bottom = 2.dp),
                    )
                }
                if (quote != null) GroupReplyQuote(
                    quote.first, quote.second, isFromMe, onTap = onQuote,
                    modifier = Modifier.widthIn(max = maxBubbleWidth).padding(bottom = 4.dp),
                )
                Column(
                    modifier = Modifier
                        .widthIn(max = maxBubbleWidth)
                        .clip(bubbleShape)
                        // Long press: react or copy (the words used to be selectable instead).
                        .combinedClickable(onClick = {}, onLongClick = { menuOpen = true })
                        .background(
                            brush = if (isFromMe) {
                                Brush.linearGradient(listOf(colors.primary, colors.primaryDark))
                            } else {
                                Brush.linearGradient(listOf(otherBubbleColor, otherBubbleColor))
                            },
                        ),
                ) {
                    parts.images.forEach { url ->
                        if (held.waits(url)) {
                            HeldMediaBox("Photo", photoSize) { held.show(url) }
                            return@forEach
                        }
                        val index = media.indexOf(url)
                        // A chat photo: as today; in Low data read up to 5 MB, then a tap box (MediaPolicy).
                        val locked = remember(url) { com.nostrvault.service.DMFile.isFileLink(url) }
                        val photo = com.nostrvault.ui.components.rememberPhotoLoad(url, emptyList(), com.nostrvault.data.model.MediaPolicy.PhotoPurpose.CHAT)
                        RetryableAsyncImage(
                            model = url,
                            readCap = if (locked) 0 else photo.readCap,
                            tapUrl = url,
                            contentDescription = "Photo",
                            contentScale = ContentScale.Crop,
                            modifier = Modifier
                                .size(photoSize)
                                .mediaZoomSource(MediaSourceKey(zoomOrigin, index), crop = true)
                                .clickable { FullScreenMediaRouter.open(media, index, zoomOrigin, minimize = false) },
                        )
                    }
                    parts.videos.forEach { url ->
                        if (held.waits(url)) {
                            HeldMediaBox("Video", photoSize) { held.show(url) }
                            return@forEach
                        }
                        val open = { FullScreenMediaRouter.open(media, media.indexOf(url), zoomOrigin, minimize = false) }
                        // A locked video (kind 15) opens here, with its size and progress; a plain link plays in the viewer.
                        if (com.nostrvault.service.DMFile.isFileLink(url)) {
                            DMLockedVideoTile(link = url, size = photoSize, onOpen = open)
                        } else {
                            DMVideoTile(size = photoSize, onClick = open)
                        }
                    }
                    // A locked audio file plays; another file says what it is.
                    parts.files.forEach { link ->
                        if (com.nostrvault.service.DMFile.label(link) == "Audio") {
                            Box(Modifier.padding(horizontal = 14.dp, vertical = 10.dp)) { com.nostrvault.ui.components.MessageAudioRow(link) }
                            return@forEach
                        }
                        Text(
                            text = remember(link) { DMAttachment.fileLine(link) },
                            color = if (isFromMe) OnAccent else PrimaryText,
                            fontSize = 15.sp,
                            modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp),
                        )
                    }
                    if (showText) {
                        // Known people's mentions are tappable names (MessageMentions).
                        MessageMentionText(
                            text = parts.text,
                            profiles = profiles,
                            onProfileClick = onProfileClick,
                            // Readable on both bubbles in light and dark: their
                            // bubble is white in light mode.
                            color = if (isFromMe) OnAccent else PrimaryText,
                            fontSize = 15.sp,
                            lineHeight = 20.sp,
                            canPay = !holdMedia,
                            emoji = message.emoji,
                            modifier = Modifier.padding(
                                start = 14.dp,
                                end = 14.dp,
                                top = 10.dp,
                                bottom = if (message.isNIP04) 4.dp else 10.dp,
                            ),
                        )
                    }
                    if (message.isNIP04) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(3.dp),
                            modifier = Modifier.padding(
                                start = 14.dp,
                                end = 14.dp,
                                top = if (showText) 0.dp else 8.dp,
                                bottom = 10.dp,
                            ),
                        ) {
                            Icon(
                                imageVector = NostrVaultIcons.LockOpen,
                                contentDescription = null,
                                tint = ZapOrange.copy(alpha = 0.8f),
                                modifier = Modifier.size(10.dp),
                            )
                            Text(
                                text = "NIP-04",
                                color = ZapOrange.copy(alpha = 0.8f),
                                fontSize = 10.sp,
                                fontWeight = FontWeight.Medium,
                            )
                        }
                    }
                }
                MessageReactMenu(
                    expanded = menuOpen,
                    onDismiss = { menuOpen = false },
                    copyText = parts.text.takeIf { it.isNotEmpty() },
                    canReact = onReact != null,
                    onPick = { content, tag -> onReact?.invoke(content, tag) },
                    onReply = onReply,
                )
                // Reactions sit over the bubble's lower corner, iMessage style; a tap shows who reacted,
                // a long press sends the same, or takes yours back.
                MessageReactionChipsWithReactors(
                    chips, me, profiles, onNeedProfiles, onProfileClick,
                    onToggle = onReact?.let { react -> { chip -> react(chip.content, MessageReactions.emojiTag(chip)) } },
                    modifier = Modifier.offset(y = (-6).dp).padding(horizontal = 8.dp),
                )
                Spacer(Modifier.height(3.dp))
                val sendState = message.sendState
                if (isFromMe && sendState != null) {
                    DMSendFooter(sendState, message.failure, onRetry, onRemove)
                } else {
                    Text(
                        // iOS: relative, "5 minutes ago".
                        text = RelativeTime.numeric(message.timestamp, System.currentTimeMillis() / 1000),
                        color = SecondaryText.copy(alpha = 0.7f),
                        fontSize = 11.sp,
                    )
                }
            }
        }
    }
}
}
